# frozen_string_literal: true

require 'open3'
require_relative '../../codegen/circt/verifier'

module RHDL
  module Sim
    module Native
      # Compile standalone hardware into the existing native ABI. Both
      # backends consume a private selected module and export physical ports.
      class RTLBuilder
        HEADER = File.expand_path('port_abi.h', __dir__)
        IDENTIFIER = /\A[a-zA-Z_][a-zA-Z_0-9]*\z/

        def initialize(backend)
          @backend = backend
        end

        def build(unit, target:, cache: nil, debug: false)
          require_relative '../../codegen/circt/tooling'
          ports = unit.interface
          unless [unit.top_name, *ports.map(&:name)].all? { |name| name.match?(IDENTIFIER) }
            raise Unsupported, "#{@backend} requires portable RTL identifiers"
          end
          unless !ports.empty? && ports.all? { |p| p.width.between?(1, 64) }
            raise Unsupported, "#{@backend} port adapter accepts scalar ports of 1 to 64 bits"
          end
          tools = { bridge: Digest::SHA256.file(HEADER).hexdigest, builder: Digest::SHA256.file(__FILE__).hexdigest }
          host = Codegen::CIRCT::Host
          sources = host::SOURCES + %w[host.rb tooling.rb arcilator_presets.rb].map { |file| File.join(File.dirname(host::SOURCE), file) }
          tools[:lowering] = Digest::SHA256.hexdigest(sources.map { |file| Digest::SHA256.file(file).digest }.join)
          tool = @backend == :verilator ? 'firtool' : 'arcilator'
          compiler = Codegen::CIRCT::Verifier.require_tool!(tool)
          tools[tool] = command(compiler, '--version').strip
          tools[:verilator] = command('verilator', '--version').strip if @backend == :verilator
          tools[:cxx] = command('c++', '--version').lines.first.strip
          tools[:llc] = command('llc', '--version').lines.first.strip if @backend == :arcilator
          Model.build(unit, backend: @backend, target: target, cache: cache, tools: tools, debug: debug,
                      file: "model.#{RbConfig::CONFIG['DLEXT']}") do |output, work, _key|
            mlir = File.join(work, 'design.mlir')
            File.write(mlir, Codegen::CIRCT::Host.project(unit.bytecode, unit.hierarchy.keys))
            if @backend == :verilator
              verilator(unit, work, mlir, output)
            else
              arcilator(unit, work, mlir, output)
            end
          end
        end

        def open(model)
          runtime = if @backend == :verilator
                      require_relative 'verilog/verilator/runtime'
                      Verilog::Verilator::Runtime
                    else
                      require_relative 'mlir/arcilator/runtime'
                      MLIR::Arcilator::Runtime
                    end
          widths = model.manifest.fetch('ports').to_h { |p| [p.fetch('name'), p.fetch('width')] }
          runtime.open(lib_path: model.path, signal_widths_by_name: widths)
        end

        private

        def command(*args)
          out, status = Open3.capture2e(*args)
          raise "#{@backend} build failed in #{args.first}\n#{out}" unless status.success?

          out
        end

        def wrapper(work, ports, body)
          path = File.join(work, 'model.cpp')
          names = ports.map(&:name)
          inputs, outputs = ports.partition { |port| port.direction == :in }
          File.write(path, <<~CPP)
            #include <cstdint>
            #include <cstring>
            static constexpr unsigned input_count = #{inputs.size};
            static const char *port_names[] = {#{names.map(&:dump).join(', ')}};
            static const char input_csv[] = #{inputs.map(&:name).join(',').dump};
            static const char output_csv[] = #{outputs.map(&:name).join(',').dump};
            #{body}
            #include "port_abi.h"
          CPP
          FileUtils.cp(HEADER, work)
          path
        end

        def verilator(unit, work, mlir, output)
          rtl = File.join(work, 'model.sv')
          result = Codegen::CIRCT::Tooling.circt_mlir_to_verilog(mlir_path: mlir, out_path: rtl)
          raise "firtool failed\n#{result[:stderr]}" unless result[:success]

          reads = []
          writes = []
          unit.interface.each_with_index do |port, i|
            field = port.name.gsub('__', '___05F')
            reads << "case #{i}: return dut.#{field};"
            next unless port.direction == :in

            writes << "case #{i}: dut.#{field} = value & #{(1 << port.width) - 1}ULL; return;"
          end
          source = wrapper(work, unit.interface, <<~CPP)
            #include "VRhdl.h"
            struct Model {
              VerilatedContext context;
              VRhdl dut{&context};
              ~Model() { dut.final(); }
              void eval() { dut.eval(); }
              uint64_t read(unsigned i) {
                switch (i) { #{reads.join(' ')} default: return 0; }
              }
              void write(unsigned i, uint64_t value) {
                switch (i) { #{writes.join(' ')} }
              }
            };
          CPP
          command('verilator', '--cc', '--exe', '--build', '--top-module', unit.top_name,
                  '--prefix', 'VRhdl', '--Mdir', File.join(work, 'objects'), '-Wno-fatal',
                  '--x-initial', '0', '--x-assign', '0', '-CFLAGS', '-fPIC', '-LDFLAGS',
                  '-shared', '-o', output, rtl, source)
        end

        def arcilator(unit, work, mlir, output)
          state_file = File.join(work, 'state.json')
          llvm = File.join(work, 'model.ll')
          object = File.join(work, 'model.o')
          mlir = Codegen::CIRCT::ArcilatorPresets.prepare(mlir, File.join(work, 'packed.mlir'))
          reset = async_domain(unit)
          args = reset ? ['--async-resets-as-sync'] : []
          command(*Codegen::CIRCT::Tooling.arcilator_command!(mlir_path: mlir, state_file: state_file,
                                                             out_path: llvm, extra_args: args))
          command('llc', '-filetype=obj', '-O2', '-relocation-model=pic', llvm, '-o', object)
          state = JSON.parse(File.read(state_file)).find { |entry| entry['name'] == unit.top_name }
          raise Unsupported, "Missing ARC state for #{unit.top_name}" unless state

          initial = Codegen::CIRCT::ArcilatorPresets.initial_symbol(state)
          size = Integer(state.fetch('numStateBytes'))
          offsets = state.fetch('states').to_h { |v| [v.fetch('name'), Integer(v.fetch('offset'))] }
          reads = []
          writes = []
          unit.interface.each_with_index do |port, i|
            offset = offsets.fetch(port.name)
            length = (port.width + 7) / 8
            raise Unsupported, 'ARC state offset out of bounds' unless offset.between?(0, size - length)

            mask = "#{(1 << port.width) - 1}ULL"
            reads << "case #{i}: std::memcpy(&value, bytes + #{offset}, #{length}); return value & #{mask};"
            next unless port.direction == :in

            writes << "case #{i}: value &= #{mask}; std::memcpy(bytes + #{offset}, &value, #{length}); return;"
          end
          source = wrapper(work, unit.interface, <<~CPP)
            extern "C" void #{unit.top_name}_eval(void *);
            #{"extern \"C\" void #{initial}(void *);" if initial}
            struct Model {
              alignas(64) uint8_t bytes[#{size}] = {};
              #{"Model() { #{initial}(bytes); }" if initial}
              void eval() {
                #{reset}
                #{unit.top_name}_eval(bytes);
              }
              uint64_t read(unsigned i) {
                uint64_t value = 0;
                switch (i) { #{reads.join(' ')} default: return 0; }
              }
              void write(unsigned i, uint64_t value) {
                switch (i) { #{writes.join(' ')} }
              }
            };
          CPP
          command('c++', '-std=c++17', '-fPIC', '-O2', '-shared', source, object, '-o', output)
        end

        # ARC's synchronous-only reset lowering is exact for an isolated
        # domain if we force one edge while reset is asserted and restore
        # the physical level. Reject mixed state instead of clocking it too.
        def async_domain(unit)
          return unless unit.hierarchy.values.any? { |mod| mod.operations.any? { |op| op.attributes.key?('isAsync') } }

          require_relative '../../codegen/circt/typed_view'
          model = Codegen::CIRCT::TypedView.lower(unit)
          domains = model.processes.map { |p| [p.clock, p.reset, p.reset_active_low, p.reset_kind] }.uniq
          clock, reset, low, kind = domains.first
          port = ->(name) { unit.interface.index { |p| p.name == name && p.direction == :in } }
          clk = port.call(clock)
          rst = port.call(reset)
          unless domains.size == 1 && kind == :async && clk && rst && model.memories.empty?
            raise Unsupported, 'Arcilator requires a single isolated asynchronous reset domain'
          end
          <<~CPP
            if (read(#{rst}) == #{low ? 0 : 1}) {
              const auto level = read(#{clk});
              write(#{clk}, 0);
              #{unit.top_name}_eval(bytes);
              write(#{clk}, 1);
              #{unit.top_name}_eval(bytes);
              write(#{clk}, level);
            }
          CPP
        end
      end
    end
  end
end
