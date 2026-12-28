# frozen_string_literal: true

require 'digest'
require 'json'
require 'open3'
require 'rbconfig'
require 'rhdl/codegen/circt/tooling'
require 'rhdl/codegen/build_manifest'
require_relative 'verilator_probes'

module RHDL
  module Examples
    module AO486
      # Compile the CPU's public bus and trace ports to one indexed ABI. The
      # generated code only differs in how a pin reaches the underlying model.
      module HdlModel
        # The host holds reset stable across both phases of the clock.
        # The ABI reads only the ports and integer registers in the state layout.
        ARC_FLAGS = %w[--async-resets-as-sync --observe-ports --observe-registers].freeze
        BUILD_ROOT = File.expand_path('../../../../tmp/ao486_arcilator', __dir__)
        HEADER = File.join(__dir__, 'hdl_abi.hpp')

        INPUTS = {
          'clk' => 1, 'rst_n' => 1, 'a20_enable' => 1,
          'cache_disable' => 1, 'interrupt_do' => 1, 'interrupt_vector' => 8,
          'avm_waitrequest' => 1, 'avm_readdatavalid' => 1, 'avm_readdata' => 32,
          'dma_address' => 24, 'dma_16bit' => 1, 'dma_write' => 1,
          'dma_writedata' => 16, 'dma_read' => 1, 'io_read_data' => 32,
          'io_read_done' => 1, 'io_write_done' => 1
        }.freeze
        OUTPUTS = {
          'interrupt_done' => 1, 'avm_address' => 30, 'avm_writedata' => 32,
          'avm_byteenable' => 4, 'avm_burstcount' => 4, 'avm_write' => 1,
          'avm_read' => 1, 'dma_readdata' => 16, 'dma_readdatavalid' => 1,
          'dma_waitrequest' => 1, 'io_read_do' => 1, 'io_read_address' => 16,
          'io_read_length' => 3, 'io_write_do' => 1, 'io_write_address' => 16,
          'io_write_length' => 3, 'io_write_data' => 32, 'trace_retired' => 1,
          'trace_wr_finished' => 1, 'trace_wr_ready' => 1, 'trace_wr_hlt_in_progress' => 1,
          'trace_wr_eip' => 32, 'trace_wr_consumed' => 4, 'trace_cs_cache' => 64,
          'trace_cs_cache_valid' => 1, 'trace_prefetch_eip' => 32, 'trace_fetch_valid' => 4,
          'trace_fetch_bytes' => 64, 'trace_dec_acceptable' => 4, 'trace_fetch_accept_length' => 4,
          'trace_prefetchfifo_accept_empty' => 1, 'trace_prefetchfifo_accept_do' => 1, 'trace_arch_new_export' => 1,
          'trace_arch_eax' => 32, 'trace_arch_ebx' => 32, 'trace_arch_ecx' => 32,
          'trace_arch_edx' => 32, 'trace_arch_esi' => 32, 'trace_arch_edi' => 32,
          'trace_arch_esp' => 32, 'trace_arch_ebp' => 32, 'trace_arch_eip' => 32
        }.freeze
        PORTS = INPUTS.merge(OUTPUTS).freeze
        HISTORY_SIGNALS = %w[
          pipeline_inst__decode_inst__eip pipeline_inst__read_inst__rd_eip
          pipeline_inst__execute_inst__exe_eip exception_inst__exc_vector exception_inst__exc_eip
        ].freeze

        module_function

        # Keep locations in the import for raising and diagnostics. Hash and
        # compile a private copy without the temporary workspace paths.
        def arcilator_input(source)
          mlir = "#{source}.arc.mlir"
          run!(RHDL::Codegen::CIRCT::Verifier.require_tool!('circt-opt'), '--mlir-disable-threading',
               '--mlir-print-debuginfo=false', source, '-o', mlir)
          mlir
        end

        def build_arcilator(import_result)
          mlir = arcilator_input(import_result.normalized_core_mlir_path)
          tooling = RHDL::Codegen::CIRCT::Tooling
          inputs = [mlir, __FILE__, HEADER, *tooling::ARC_SOURCES]
          digest = Digest::SHA256.hexdigest(inputs.map { |path| Digest::SHA256.file(path).hexdigest }.join)
          dir = File.join(BUILD_ROOT, digest)
          FileUtils.mkdir_p(dir)
          library = File.join(dir, "ao486.#{RbConfig::CONFIG.fetch('DLEXT')}")
          state_path = File.join(dir, 'cpu.state.json')
          RHDL::Codegen::BuildManifest.build(
            inputs: inputs, input_names: { mlir => 'ao486.mlir' }, outputs: [library, state_path],
            tools: %w[circt-opt arcilator clang llc clang++],
            options: { top: 'ao486', flags: ARC_FLAGS }
          ) do
            prepared = tooling.prepare_arcilator_input_from_circt_mlir(
              mlir_path: mlir, work_dir: dir, base_name: 'cpu', top: 'ao486'
            )
            llvm = File.join(dir, 'cpu.ll')
            run!(*tooling.arcilator_command!(
              mlir_path: tooling.arcilator_input_path!(prepared), state_file: state_path,
              out_path: llvm, extra_args: ARC_FLAGS
            ))
            wrapper = File.join(dir, 'model.cpp')
            File.write(wrapper, arcilator_source(JSON.parse(File.read(state_path))))
            obj = File.join(dir, 'cpu.o')
            # Keep Clang's IR optimizations for long guest runs. The llc
            # shipped with CIRCT selects instructions much faster on this CPU.
            optimized = File.join(dir, 'cpu.opt.ll')
            run!('clang', '-fPIC', '-O2', '-S', '-emit-llvm', llvm, '-o', optimized)
            run!('llc', '-O2', '-filetype=obj', '-relocation-model=pic', optimized, '-o', obj)
            File.unlink(optimized)
            run!('clang++', '-std=c++17', '-O2', '-shared', '-fPIC', wrapper, obj, '-o', "#{library}.tmp")
            File.rename("#{library}.tmp", library)
          end
          { import_result: import_result, build_dir: dir, library_path: library }
        end

        def run!(*args)
          output, status = Open3.capture2e(*args)
          raise "Failed to build AO486 with #{args.first}\n#{output}" unless status.success?
        end

        def arcilator_source(modules)
          mod = modules.find { |entry| entry.fetch('name') == 'ao486' }
          raise 'Missing ao486 Arcilator state layout' unless mod

          states = mod.fetch('states')
          pins = PORTS.map do |name, bits|
            type = INPUTS.key?(name) ? 'input' : 'output'
            pin = states.find { |s| s['name'] == name && s['type'] == type && s['numBits'] == bits }
            raise "Missing #{bits}-bit AO486 #{type} #{name}" unless pin

            [name, pin]
          end.to_h
          states.each do |entry|
            next unless entry['type'] == 'register' && entry['numBits'].between?(1, 64)

            name = entry.fetch('name').gsub('/', '__')
            pins[name] ||= entry if name.match?(/\A\w+\z/)
          end
          # The exception register has an additional valid bit above the vector.
          vector = pins.fetch('exception_inst__exc_vector_full')
          pins['exception_inst__exc_vector'] ||= vector.merge('numBits' => 8)
          size = Integer(mod.fetch('numStateBytes'))
          reads = {}
          writes = {}
          pins.each do |name, pin|
            offset = Integer(pin.fetch('offset'))
            width = pin.fetch('numBits')
            length = (width + 7) / 8
            raise "Invalid AO486 state offset for #{name}" if offset.negative? || offset + length > size

            mask = "0x#{((1 << width) - 1).to_s(16)}ULL"
            reads[name] = "std::memcpy(&value, state + #{offset}, #{length}); return value & #{mask};"
            next unless INPUTS.key?(name) || pin['type'] == 'register'

            writes[name] = "value &= #{mask}; std::memcpy(state + #{offset}, &value, #{length});"
          end
          declarations = <<~CPP
            extern "C" void ao486_eval(uint8_t*);
            #{RHDL::Codegen::CIRCT::ArcilatorPresets.initializer(mod['initialFnSym'])}
          CPP
          source(reads, writes, declarations: declarations, model: <<~CPP)
            alignas(64) uint8_t state[#{size}];
            void eval() { ao486_eval(state); }
            void reset() {
              std::memset(state, 0, sizeof(state));
              rhdl_arc_initialize(state);
              eval();
            }
          CPP
        end

        def verilator_source
          reads = PORTS.keys.to_h { |name| [name, "return dut->#{name};"] }
          writes = INPUTS.to_h { |name, width| [name, "dut->#{name} = value & #{(1 << width) - 1}ULL;"] }
          VerilatorProbes.fields.each do |name, path|
            reads[name] = "return root->#{path};"
            writes[name] = "root->#{path} = value;" if VerilatorProbes::WRITABLE.include?(name)
          end
          reads.merge!(VerilatorProbes.computed)
          declarations = <<~CPP
            #include "Vao486.h"
            #include "Vao486___024root.h"
            #include "verilated.h"
            double sc_time_stamp() { return 0; }
          CPP
          source(reads, writes, declarations: declarations, root: 'auto* root = dut->rootp;', model: <<~CPP)
            Vao486 *dut = nullptr;
            ~Model() { delete dut; }
            void eval() { dut->eval(); }
            void reset() {
              delete dut;
              const char *args[] = {""};
              Verilated::commandArgs(1, args);
              dut = new Vao486();
              dut->clk = 0;
              dut->rst_n = 0;
              eval();
            }
          CPP
        end

        def source(reads, writes, declarations:, model:, root: '')
          index = reads.keys.each_with_index.to_h
          labels = (PORTS.keys + HISTORY_SIGNALS).map { |name| "P_#{name} = #{index.fetch(name)}" }
          read_cases = reads.map { |name, code| "case #{index.fetch(name)}: #{code}" }
          write_cases = writes.map { |name, code| "case #{index.fetch(name)}: #{code} return true;" }
          <<~CPP
            #include <cstdint>
            #include <cstdlib>
            #include <cstring>
            #{declarations}
            enum { #{labels.join(",\n")}, SIGNAL_COUNT = #{index.size} };
            static const char *signal_names[] = {#{index.keys.map(&:dump).join(',')}};
            static const char *input_names = "#{INPUTS.keys.join(',')}";
            static const char *output_names = "#{OUTPUTS.keys.join(',')}";
            struct Model {
              #{model}
              uint64_t read(unsigned idx) const {
                #{root}
                uint64_t value = 0;
                switch (idx) {
                  #{read_cases.join("\n")}
                  default: return 0;
                }
              }
              bool write(unsigned idx, uint64_t value) {
                #{root}
                switch (idx) {
                  #{write_cases.join("\n")}
                  default: return false;
                }
              }
            };
            #{File.read(HEADER)}
          CPP
        end
      end
    end
  end
end
