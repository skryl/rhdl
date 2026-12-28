# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'web_arcilator_build'
require_relative 'web_verilator_build'
require 'rhdl/codegen/circt/tooling'

module RHDL
  module CLI
    module Tasks
      # Compile both external simulators from the same fresh handwritten
      # hierarchy. Each is statically linked with the Rust Game Boy host.
      module WebGameBoyBuild
        extend WebVerilatorBuild
        extend WebArcilatorBuild

        PROJECT_ROOT = File.expand_path('../../../../..', __dir__)
        SOURCE = File.join(PROJECT_ROOT, 'lib/rhdl/sim/native/ir/gameboy_wasm')
        BUILD_DIR = File.join(PROJECT_ROOT, 'web/build/gameboy')
        PKG_DIR = File.join(PROJECT_ROOT, 'web/assets/pkg')
        VERILOG_DIR = BUILD_DIR
        TOP_MODULE = 'game_boy_gameboy'
        VERILATOR_PREFIX = 'Vgameboy'
        VERILOG_FILE = File.join(BUILD_DIR, 'gameboy.v')
        WRAPPER_SOURCE = File.join(SOURCE, 'model.cpp')
        COMPAT_SOURCE = File.join(BUILD_DIR, 'compat.cpp')
        MODEL_FLAGS = %w[--x-initial 0 --savable].freeze
        CXX_FLAGS = [].freeze
        LINK_EXPORTS = %w[
          sim_create sim_destroy sim_free_error sim_wasm_alloc sim_wasm_dealloc
          sim_get_caps sim_signal sim_exec sim_trace sim_blob
          runner_get_caps runner_mem runner_run runner_control runner_probe
        ].freeze
        INITIAL_MEMORY = 64 * 1024 * 1024
        DEFAULT_VERILATOR_ROOT = '/usr/share/verilator'
        TOOLS = RHDL::Codegen::CIRCT::Tooling

        # Ordering and widths are obtained from the actual top ports.
        BUS_OUTPUTS = %w[cart_rd cart_wr cart_di ext_bus_addr ext_bus_a15 boot_rom_addr
                         lcd_ce lcd_clkena lcd_vsync lcd_data_gb].freeze
        RAM = %w[vram0 vram1 zpram wram].freeze
        LY = 'gb_core/video_unit/v_cnt_q'

        def self.build(dest_dir: PKG_DIR)
          require File.join(PROJECT_ROOT, 'examples/gameboy/hdl/gameboy')
          FileUtils.mkdir_p([BUILD_DIR, dest_dir])
          source = File.join(BUILD_DIR, 'gameboy.mlir')
          mlir = RHDL::Examples::GameBoy::Gameboy.to_mlir_hierarchy(top_name: TOP_MODULE, fresh: true)
          File.write(source, mlir)
          Dir.mktmpdir('arc-', BUILD_DIR) do |dir|
            model = compile_arc(source, dir)
            states = model.fetch('states').to_h { |state| [state.fetch('name'), state] }
            ports = states.select { |_, state| %w[input output].include?(state.fetch('type')) }
            ports[LY] = states.fetch(LY)
            build_arc_model(dir, dest_dir, model, states, ports)
            build_verilated_model(source, dest_dir, ports)
          end
          true
        end

        def self.compile_arc(source, dir)
          prepared = TOOLS.prepare_arcilator_input_from_circt_mlir(
            mlir_path: source, work_dir: dir, base_name: 'gameboy', top: TOP_MODULE
          )
          input = TOOLS.arcilator_input_path!(prepared)
          state = File.join(dir, 'state.json')
          llvm = File.join(dir, 'gameboy.ll')
          run_tool!(*TOOLS.arcilator_command!(
            mlir_path: input, state_file: state, out_path: llvm,
            extra_args: %w[--async-resets-as-sync --observe-registers --observe-memories]
          ))
          File.write(llvm, rewrite_llvm_ir_for_wasm32(File.read(llvm)))
          run_tool!('clang', '--target=wasm32-unknown-unknown', '-O3', '-c', '-fPIC',
                    '-Wno-override-module', llvm, '-o', File.join(dir, 'arc.o'))
          JSON.parse(File.read(state)).find { |mod| mod['name'] == TOP_MODULE } ||
            raise("Missing #{TOP_MODULE} in Arcilator state")
        end

        def self.build_arc_model(dir, dest_dir, model, states, ports)
          ram = RAM.map do |name|
            entry = states.fetch("gb_core/#{name}/mem_ext")
            raise "Invalid #{name} layout" unless entry.values_at('numBits', 'stride', 'depth') == [8, 1, 8192]

            "model.state + #{entry.fetch('offset')}"
          end
          schema = Digest::SHA256.digest(JSON.generate(model)).bytes.join(',')
          header = <<~CPP
            #define RHDL_ARC
            static const uint8_t schema[] = {#{schema}};
            #{RHDL::Codegen::CIRCT::ArcilatorPresets.initializer(model['initialFnSym'])}
            extern "C" void #{TOP_MODULE}_eval(void*);
            struct Model {
                alignas(16) uint8_t state[#{model.fetch('numStateBytes')}] = {};
                Model() { rhdl_arc_initialize(state); }
                void eval() { #{TOP_MODULE}_eval(state); }
            };
          CPP
          header << accessors(ports, ram) do |_, entry|
            bits = entry.fetch('numBits') > 8 ? 16 : 8
            raise 'Misaligned Arcilator signal' unless (entry.fetch('offset') % (bits / 8)).zero?

            "*reinterpret_cast<uint#{bits}_t*>(model.state + #{entry.fetch('offset')})"
          end
          File.write(File.join(dir, 'model.hpp'), header)
          object = File.join(dir, 'model.o')
          compile_cpp_to_obj(WRAPPER_SOURCE, object)
          link_model(dir, dest_dir, 'arcilator', ports, [File.join(dir, 'arc.o'), object])
        end

        def self.build_verilated_model(source, dest_dir, ports)
          result = TOOLS.circt_mlir_to_verilog(mlir_path: source, out_path: VERILOG_FILE)
          raise "Game Boy Verilog export failed: #{result[:stderr]}" unless result[:success]

          generate_compat_source
          Dir.mktmpdir('obj-', BUILD_DIR) do |dir|
            generate_verilator_cpp(dir)
            generate_clock_schedule(dir)
            header = +<<~CPP
              #include "Vgameboy.h"
              #include "Vgameboy___024root.h"
              using Model = Vgameboy;
              // The Rust debugger maps each of these arrays as 8192 bytes.
              inline uint8_t* memory(VlUnpacked<uint8_t, 8192>& bytes) { return &bytes[0]; }
            CPP
            prefix = "model.rootp->#{TOP_MODULE}__DOT__gb_core__DOT__"
            ram = RAM.map { |name| "memory(#{prefix}#{name}__DOT__mem_ext__DOT__Memory)" }
            header << accessors(ports, ram) do |name, _|
              name == LY ? "#{prefix}video_unit__DOT__v_cnt_q" : "model.#{name}"
            end
            File.write(File.join(dir, 'model.hpp'), header)
            objects = compile_objects(dir, optimization: '-O3')
            save = File.join(dir, 'verilated_save.o')
            compile_cpp_to_obj(File.join(resolved_verilator_root, 'include/verilated_save.cpp'), save)
            link_model(dir, dest_dir, 'verilator', ports, [*objects, save])
          end
        end

        # Use the same source, top, Verilator and elaboration flags as --cc.
        # Only regenerating the model needs JSON support in the build tools.
        def self.generate_clock_schedule(dir)
          require_relative 'gameboy_schedule/scheduler'

          run_verilator(dir, '--json-only', '--flatten')
          tree = JSON.parse(File.read(File.join(dir, "#{VERILATOR_PREFIX}.tree.json")), max_nesting: false)
          header = File.read(File.join(dir, "#{VERILATOR_PREFIX}___024root.h"))
          design = GameBoySchedule::Design.new(tree, header)
          File.write(File.join(dir, 'clock.hpp'), GameBoySchedule::Scheduler.new(design).generate)
        rescue StandardError => e
          raise "Cannot schedule Game Boy model (requires Verilator 5.032 --json-only): #{e.message}"
        end

        def self.accessors(ports, ram)
          drive = []
          sample = []
          debug = []
          ports.each_with_index do |(name, entry), idx|
            raise "Invalid Game Boy signal #{name}" unless name == LY || name.match?(/\A\w+\z/)
            raise "Unexpected port width for #{name}" unless (1..16).cover?(entry.fetch('numBits'))

            accessor = yield name, entry
            if entry.fetch('type') == 'input'
              drive << "#{accessor} = pins[#{idx}];"
            else
              group = BUS_OUTPUTS.include?(name) ? sample : debug
              group << "pins[#{idx}] = #{accessor};"
            end
          end
          <<~CPP
            inline void drive_inputs(Model& model, const uint32_t* pins) {
                #{drive.join("\n    ")}
            }
            inline void sample_bus(Model& model, uint32_t* pins) {
                #{sample.join("\n    ")}
            }
            inline void observe(Model& model, uint32_t* pins) {
                #{debug.join("\n    ")}
            }
            inline uint8_t* ram(Model& model, uint32_t bank) {
                uint8_t* regions[] = {#{ram.join(', ')}};
                return bank < 4 ? regions[bank] : nullptr;
            }
          CPP
        end

        def self.rust_ports(ports, backend)
          index = ports.keys.each_with_index.to_h
          signals = ports.map do |name, port|
            name = 'gb_core__video_unit__v_cnt' if name == LY
            "(#{name.inspect}, #{port.fetch('numBits')}, #{port.fetch('type') == 'input'})"
          end
          names = ->(type) { ports.filter_map { |name, entry| name if entry['type'] == type }.join(',') }
          <<~RUST
            const MAGIC: &[u8; 4] = b"GB#{backend == 'arcilator' ? 'A' : 'V'}\\x01";
            const SIGNALS: &[(&str, u32, bool)] = &[#{signals.join(",\n")}];
            const INPUTS: &str = "#{names.call('input')}";
            const OUTPUTS: &str = "#{names.call('output')}";
            const SCHEDULE_AVAILABLE: bool = #{backend == 'verilator'};
            const CLOCK: usize = #{index.fetch('clk_sys')};
            fn schedule_inputs(pins: &[u32]) -> bool {
                // GbBus drives speedup high on the first (ordinary) low edge.
                pins[#{index.fetch('reset')}] == 0 && pins[#{index.fetch('is_gbc')}] == 0 && pins[#{index.fetch('is_sgb')}] == 0
            }
            const LY: usize = #{index.fetch(LY)};
            const LCD_ON: usize = #{index.fetch('lcd_on')};
            const PORTS: GbPorts = GbPorts {
                clk: Some(#{index.fetch('clk_sys')}), reset: Some(#{index.fetch('reset')}),
                speedup: Some(#{index.fetch('speedup')}), ce: None, ce_n: None, ce_2x: None,
                cart_rd: Some(#{index.fetch('cart_rd')}), cart_wr: Some(#{index.fetch('cart_wr')}),
                cart_di: Some(#{index.fetch('cart_di')}), cart_do: Some(#{index.fetch('cart_do')}),
                addr: Some(#{index.fetch('ext_bus_addr')}), a15: Some(#{index.fetch('ext_bus_a15')}),
                boot_addr: Some(#{index.fetch('boot_rom_addr')}), boot_do: Some(#{index.fetch('boot_rom_do')}),
                lcd_ce: Some(#{index.fetch('lcd_ce')}), lcd_enable: Some(#{index.fetch('lcd_clkena')}),
                lcd_vsync: Some(#{index.fetch('lcd_vsync')}), lcd_data: Some(#{index.fetch('lcd_data_gb')}),
                cpu_do: None, vram_addr: None, vram_we: None, zpram_addr: None,
                zpram_we: None, wram_addr: None, wram_we: None,
            };
          RUST
        end

        def self.link_model(dir, dest, backend, ports, objects)
          path = File.join(dir, 'ports.rs')
          File.write(path, rust_ports(ports, backend))
          library = File.join(dir, 'libboard.a')
          run_tool!({ 'RHDL_GB_PORTS' => path }, 'rustc', '--edition=2021', '--target=wasm32-unknown-unknown',
                    '--crate-type=staticlib', '-Copt-level=3', '-Cpanic=abort',
                    "--remap-path-prefix=#{PROJECT_ROOT}=rhdl", "--remap-path-prefix=#{dir}=obj",
                    File.join(SOURCE, 'runner.rs'), '-o', library)
          output = File.join(dir, "gameboy_#{backend}.wasm")
          link_wasm([library, *objects], output: output, optimization: '-O3')
          FileUtils.cp(output, dest)
        end
      end
    end
  end
end
