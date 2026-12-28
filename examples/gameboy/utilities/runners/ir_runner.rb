# frozen_string_literal: true

# Game Boy IR Simulator Runner
# High-performance IR-level simulation using batched Rust execution
#
# Usage:
#   runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :interpret)
#   runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :jit)
#   runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
#   runner.reset
#   runner.run_steps(100)

require_relative '../hdl_loader'
require_relative '../output/speaker'
require_relative '../renderers/lcd_renderer'
require_relative '../clock_enable_waveform'
require_relative '../import/cpu_probes'
require 'json'

module RHDL
  module Examples
    module GameBoy
      # Utility module for exporting Gameboy component to IR
      module GameBoyIr
      class << self
        # Get the CIRCT node graph for the Gameboy component (shallow module view)
        def behavior_ir(component_class: ::RHDL::Examples::GameBoy::Gameboy)
          component_class.to_circt_nodes
        end

        # Get the flattened Behavior IR (includes all subcomponent logic)
        def flat_ir(component_class: ::RHDL::Examples::GameBoy::Gameboy)
          component_class.to_flat_circt_nodes
        end

        # Explicit export for consumers with saved JSON fixtures
        def ir_json(component_class: ::RHDL::Examples::GameBoy::Gameboy, backend: :interpreter)
          ir = flat_ir(component_class: component_class)
          RHDL::Sim::Native::IR.sim_json(ir, backend: backend)
        end

        # Get stats about the IR
        def stats(component_class: ::RHDL::Examples::GameBoy::Gameboy)
          ir = behavior_ir(component_class: component_class)
          {
            port_count: ir.ports.length,
            net_count: ir.nets.length,
            reg_count: ir.regs.length,
            assign_count: ir.assigns.length,
            process_count: ir.processes.length,
            inputs: ir.ports.select { |p| p.direction == :in }.map(&:name),
            outputs: ir.ports.select { |p| p.direction == :out }.map(&:name)
          }
        end
      end
    end

    # High-performance IR-level runner
    class IrRunner
      attr_reader :sim

      IMPORT_DEBUG_SIGNALS = Import::CpuProbes::FLAT.merge(
        lcd_on: 'lcd_on', lcd_clkena: 'lcd_clkena', lcd_vsync: 'lcd_vsync',
        gb_core_boot_rom_enabled: 'gb_core__boot_rom_enabled',
        video_lcdc: 'gb_core__video__lcdc', video_scy: 'gb_core__video__scy',
        video_scx: 'gb_core__video__scx', video_h_cnt: 'gb_core__video__h_cnt',
        video_v_cnt: 'gb_core__video__v_cnt'
      ).freeze

      # Match the signal names exposed by the Verilator and Arcilator
      # runners even when the implementation is the handwritten SM83.
      HANDWRITTEN_DEBUG_SIGNALS = {
        gb_core_cpu_pc: 'gb_core__cpu__debug_pc', gb_core_cpu_ir: 'gb_core__cpu__debug_ir',
        gb_core_cpu_tstate: 'gb_core__cpu__debug_t_state', gb_core_cpu_mcycle: 'gb_core__cpu__debug_m_cycle',
        gb_core_cpu_addr: 'gb_core__cpu__addr_bus', gb_core_cpu_di: 'gb_core__cpu__data_in',
        gb_core_cpu_do: 'gb_core__cpu__data_out', gb_core_cpu_m1_n: 'gb_core__cpu__m1_n',
        gb_core_cpu_mreq_n: 'gb_core__cpu__mreq_n', gb_core_cpu_iorq_n: 'gb_core__cpu__iorq_n',
        gb_core_cpu_rd_n: 'gb_core__cpu__rd_n', gb_core_cpu_wr_n: 'gb_core__cpu__wr_n',
        video_lcdc: 'gb_core__video_unit__lcdc', video_scy: 'gb_core__video_unit__scy',
        video_scx: 'gb_core__video_unit__scx', video_h_cnt: 'gb_core__video_unit__h_cnt',
        video_v_cnt: 'gb_core__video_unit__v_cnt'
      }.freeze

      # Screen dimensions
      SCREEN_WIDTH = 160
      SCREEN_HEIGHT = 144

      # Memory map constants
      ROM_BANK_0_END = 0x3FFF
      ROM_BANK_N_END = 0x7FFF
      VRAM_START = 0x8000
      VRAM_END = 0x9FFF
      WRAM_START = 0xC000
      WRAM_END = 0xDFFF

      # Boot ROM paths (relative to the gameboy directory)
      DMG_BOOT_ROM_PATH = File.expand_path('../../software/roms/dmg_boot.bin', __dir__)

      def runner_verbose?
        return true if ENV['RHDL_RUNNER_VERBOSE'] == '1'
        return false if ENV['RSPEC_QUIET_OUTPUT'] == '1'
        return false if defined?(RSpec)

        true
      end

      def log(message)
        puts(message) if runner_verbose?
      end

      # Initialize the Game Boy IR runner
      # @param backend [Symbol] :interpret, :jit, or :compile
      # @param hdl_dir [String, nil] Optional HDL directory override.
      # @param top [String, nil] Imported top component/module override for imported HDL trees.
      # @param retain_ir_json [Boolean] Keep the compiled input available after loading.
      # @param plan [String, nil] Immutable program for the handwritten board.
      # @param ir_json [String, nil] Explicit legacy payload.
      def initialize(backend: :interpret, hdl_dir: nil, top: nil, retain_ir_json: true, plan: nil, ir_json: nil)
        require 'rhdl/codegen'
        require 'rhdl/sim/native/ir/simulator'
        native = RHDL::Sim::Native::IR
        if ir_json || plan
          raise ArgumentError, 'Pass either plan or ir_json' if ir_json && plan
          raise ArgumentError, 'ir_json or plan cannot be combined with hdl_dir or top' if hdl_dir || top
          raise ArgumentError, 'ir_json must be a runtime JSON string' if ir_json && !ir_json.is_a?(String)
        end

        backend_names = { interpret: "Interpreter", jit: "JIT", compile: "Compiler" }
        log "Initializing Game Boy IR simulation [#{backend_names[backend]}]..."
        start_time = Time.now

        @backend = backend
        payload = if ir_json
                    ir_json.frozen? ? ir_json : ir_json.dup.freeze
                  elsif plan
                    plan.is_a?(native::Plan) ? plan : native::Plan.load(plan)
                  else
                    component_class = resolve_component_class(hdl_dir: hdl_dir, top: top&.to_s)
                    native.compiled_plan(component_class.to_circt_design, backend: backend)
                  end
        @sim = RHDL::Sim::Native::IR::Simulator.new(
          payload, backend: backend, input_format: ir_json ? :circt : :plan, retain_ir_json: retain_ir_json
        )
        if (ir_json || plan) && !(@sim.gameboy_mode? && input_names.include?('speedup'))
          @sim.close
          raise ArgumentError, 'Expected the handwritten Game Boy board'
        end

        elapsed = Time.now - start_time
        log "  IR loaded in #{elapsed.round(2)}s"
        log "  Native backend: Rust (optimized)"
        log "  Signals: #{@sim.signal_count}, Registers: #{@sim.reg_count}"

        @cycles = 0
        @halted = false
        @screen_dirty = false

        # Memory
        @rom = []
        @ram = Array.new(64 * 1024, 0)

        # Speaker audio simulation
        @speaker = Speaker.new
        @prev_audio = 0

        @use_batched = @sim.native? && @sim.runner_mode?
        if @use_batched && requires_manual_clock_enable_drive? && !@sim.gameboy_mode?
          @use_batched = false
          log "  Batched execution: disabled (manual CE drive required for imported top)"
        end

        if @use_batched
          log "  Batched execution: enabled"
        end

        # Check for Game Boy mode specifically
        if @sim.gameboy_mode?
          log "  Game Boy mode: enabled"
        end

        @sim.reset
        @clock_enable_phase = 0
        initialize_inputs

        # Load boot ROM if available
        load_boot_rom if File.exist?(DMG_BOOT_ROM_PATH)
      end

      def plan_bytes
        @sim.plan_bytes
      end

      def ir_json
        @sim.ir_json
      end

      def native?
        @sim.native?
      end

      def simulator_type
        @sim.simulator_type
      end

      def initialize_inputs
        @clock_enable_phase = 0
        poke_if_available('reset', 0)
        poke_if_available('clk_sys', 0)
        poke_if_available('speedup', 1) if input_names.include?('speedup')
        drive_clock_enable_inputs(falling_edge: false)
        poke_if_available('joystick', 0xFF)
        @joystick_state = 0xFF
        poke_if_available('joy_din', 0xF)
        poke_if_available('is_gbc', 0)
        poke_if_available('isGBC', 0)
        poke_if_available('is_sgb', 0)
        poke_if_available('isSGB', 0)
        poke_if_available('cart_oe', 1)
        poke_if_available('real_cgb_boot', 0)
        poke_if_available('cgb_boot_download', 0)
        poke_if_available('dmg_boot_download', 0)
        poke_if_available('sgb_boot_download', 0)
        poke_if_available('ioctl_wr', 0)
        poke_if_available('ioctl_addr', 0)
        poke_if_available('ioctl_dout', 0)
        poke_if_available('boot_gba_en', 0)
        poke_if_available('fast_boot_en', 0)
        poke_if_available('audio_no_pops', 0)
        poke_if_available('extra_spr_en', 0)
        poke_if_available('megaduck', 0)
        poke_if_available('gg_reset', 0)
        poke_if_available('gg_en', 0)
        poke_if_available('gg_code', 0)
        poke_if_available('serial_clk_in', 0)
        poke_if_available('serial_data_in', 1)
        poke_if_available('increaseSSHeaderCount', 0)
        poke_if_available('cart_ram_size', 0)
        poke_if_available('save_state', 0)
        poke_if_available('load_state', 0)
        poke_if_available('savestate_number', 0)
        poke_if_available('SaveStateExt_Dout', 0)
        poke_if_available('Savestate_CRAMReadData', 0)
        poke_if_available('SAVE_out_Dout', 0)
        poke_if_available('SAVE_out_done', 1)
        poke_if_available('rewind_on', 0)
        poke_if_available('rewind_active', 0)
        @sim.evaluate unless @use_batched
        update_joypad_input
      end

      def poke_input(name, value)
        @sim.poke(name, value)
      end

      def peek_output(name)
        @sim.peek(name)
      end

      def load_rom(bytes, base_addr: 0)
        bytes = bytes.bytes if bytes.is_a?(String)
        @rom = bytes.dup

        if @use_batched
          @sim.load_rom(bytes)
        end

        log "Loaded #{@rom.length} bytes ROM"
      end

      def load_ram(bytes, base_addr:)
        bytes = bytes.bytes if bytes.is_a?(String)

        if @use_batched
          @sim.runner_load_memory(bytes, base_addr, false)
        else
          bytes.each_with_index do |byte, i|
            addr = base_addr + i
            @ram[addr] = byte if addr < @ram.size
          end
        end
      end

      # Load the DMG boot ROM (256 bytes)
      # @param bytes [String, Array<Integer>] boot ROM data or path to file
      def load_boot_rom(bytes = nil)
        # Default to DMG boot ROM if no data provided
        if bytes.nil?
          if File.exist?(DMG_BOOT_ROM_PATH)
            bytes = File.binread(DMG_BOOT_ROM_PATH)
            log "Loading default DMG boot ROM from #{DMG_BOOT_ROM_PATH}"
          else
            log "Warning: DMG boot ROM not found at #{DMG_BOOT_ROM_PATH}"
            return
          end
        elsif bytes.is_a?(String) && !bytes.include?("\x00") && File.exist?(bytes)
          # If it's a path, read the file
          bytes = File.binread(bytes)
        end

        bytes = bytes.bytes if bytes.is_a?(String)

        if @use_batched && @sim.respond_to?(:load_boot_rom)
          @sim.load_boot_rom(bytes)
          log "Loaded #{bytes.length} bytes boot ROM"
          @boot_rom_loaded = true
        else
          @boot_rom = bytes.dup
          log "Loaded #{bytes.length} bytes boot ROM (software-driven)"
          @boot_rom_loaded = true
        end
      end

      def boot_rom_loaded?
        @boot_rom_loaded || false
      end

      def reset
        @clock_enable_phase = 0
        if @use_batched && @sim.gameboy_mode?
          ClockEnableWaveform.reset_native(@sim, input_names)
        elsif @use_batched
          poke_input('reset', 1)
          @sim.runner_run_cycles(1, 0, false)
          poke_input('reset', 0)
          @sim.runner_run_cycles(10, 0, false)
        else
          poke_input('reset', 1)
          run_cycles(10)
          poke_input('reset', 0)
          run_cycles(100)
        end

        # Initialize joystick to all buttons released (active low, 0xFF = no buttons)
        poke_input('joystick', 0xFF)
        @joystick_state = 0xFF
        update_joypad_input

        @cycles = 0
        @halted = false
      end

      # Run N machine cycles
      def run_steps(steps)
        if @use_batched
          run_steps_batched(steps)
        else
          steps.times { run_machine_cycle }
        end
      end

      # Batched execution
      def run_steps_batched(steps)
        # Use Game Boy specific cycles if available (with framebuffer capture)
        if @sim.respond_to?(:run_gb_cycles) && @sim.gameboy_mode?
          result = @sim.run_gb_cycles(steps)
          @cycles += result[:cycles_run]
          @screen_dirty = true if result[:frames_completed] > 0
        else
          result = @sim.runner_run_cycles(steps, 0, false)
          @cycles += result[:cycles_run]
          @screen_dirty = true if result[:screen_dirty]
        end
      end

      def run_machine_cycle
        4.times { run_clock_cycle }
        @cycles += 1
      end

      def run_clock_cycle
        poke_if_available('clk_sys', 0)
        drive_clock_enable_inputs(falling_edge: true)
        @sim.tick
        update_joypad_input

        # Handle memory access
        handle_memory_access

        # Keep CE asserted through the rising edge so imported tops that gate
        # state updates on CE/CE_N actually advance.
        drive_clock_enable_inputs(falling_edge: false)
        poke_if_available('clk_sys', 1)
        @sim.tick
        @clock_enable_phase = ClockEnableWaveform.advance_phase(@clock_enable_phase)
      end

      def run_cycles(n)
        n.times { run_clock_cycle }
      end

      def handle_memory_access
        if @boot_rom_loaded && @boot_rom && signal_available?('boot_rom_addr') && signal_available?('boot_rom_do')
          boot_addr = safe_peek('boot_rom_addr') & 0xFF
          poke_if_available('boot_rom_do', @boot_rom[boot_addr] || 0)
        elsif @boot_rom_loaded && @boot_rom && signal_available?('sel_boot_rom') && safe_peek('sel_boot_rom') == 1
          boot_addr = safe_peek('boot_rom_addr') & 0xFF
          poke_if_available('boot_rom_do', @boot_rom[boot_addr] || 0)
        end

        addr = safe_peek('ext_bus_addr')
        a15 = safe_peek('ext_bus_a15')
        full_addr = (a15 << 15) | addr

        cart_rd = safe_peek('cart_rd')

        if cart_rd == 1
          data = read(full_addr)
          poke_input('cart_do', data)
        end
      end

      def read(addr)
        addr &= 0xFFFF

        if @use_batched && @sim.gameboy_mode?
          @sim.runner_read_memory(addr, 1).first || 0xFF
        elsif addr <= ROM_BANK_N_END
          @rom[addr] || 0
        elsif @use_batched
          data = @sim.runner_read_memory(addr, 1)
          data[0] || 0
        else
          @ram[addr] || 0
        end
      end

      def write(addr, value)
        addr &= 0xFFFF

        if @use_batched
          @sim.runner_write_memory(addr, [value & 0xFF])
        else
          @ram[addr] = value & 0xFF if addr < @ram.size
        end
      end

      def inject_key(button)
        current = @joystick_state || safe_peek('joystick') || 0xFF
        @joystick_state = current & ~(1 << button)
        poke_input('joystick', @joystick_state)
        update_joypad_input
      end

      def release_key(button)
        current = @joystick_state || safe_peek('joystick') || 0xFF
        @joystick_state = current | (1 << button)
        poke_input('joystick', @joystick_state)
        update_joypad_input
      end

      def read_framebuffer
        # Use native framebuffer capture if available
        if @use_batched && @sim.respond_to?(:read_framebuffer) && @sim.gameboy_mode?
          # Get flat 1D array from native code and reshape to 2D
          flat = @sim.read_framebuffer
          Array.new(SCREEN_HEIGHT) do |y|
            Array.new(SCREEN_WIDTH) do |x|
              flat[y * SCREEN_WIDTH + x] || 0
            end
          end
        else
          # Placeholder when native capture not available
          Array.new(SCREEN_HEIGHT) { Array.new(SCREEN_WIDTH, 0) }
        end
      end

      def read_screen
        # The PPU advances on enabled clocks. Host cycles alone do not
        # identify the active scanline after a stall or a restored state.
        counter = %w[gb_core__video_unit__v_cnt video__v_cnt].find { |name| @sim.has_signal?(name) }
        ly = counter ? peek_output(counter) : 'unavailable'
        ["Game Boy LCD (IR)", "LY: #{ly}", "Cycles: #{@cycles}"]
      end

      def screen_dirty?
        @screen_dirty
      end

      def clear_screen_dirty
        @screen_dirty = false
      end

      def render_lcd_braille(chars_wide: 80, invert: false)
        renderer = LcdRenderer.new(chars_wide: chars_wide, invert: invert)
        renderer.render_braille(read_framebuffer)
      end

      def render_lcd_color(chars_wide: 80, invert: false)
        renderer = LcdRenderer.new(chars_wide: chars_wide, invert: invert)
        renderer.render_color(read_framebuffer)
      end

      def safe_peek(name)
        peek_output(name)
      rescue StandardError
        0
      end

      def poke_if_available(name, value)
        poke_input(name, value) if signal_available?(name)
      rescue StandardError
        nil
      end

      def drive_clock_enable_inputs(falling_edge:)
        return unless requires_manual_clock_enable_drive?

        values = ClockEnableWaveform.values_for_phase(@clock_enable_phase)
        poke_if_available('ce', values[:ce])
        poke_if_available('ce_n', values[:ce_n])
        poke_if_available('ce_2x', values[:ce_2x])
      end

      def update_joypad_input
        return unless signal_available?('joy_din')
        return unless signal_available?('joy_p54')

        joy = (@joystick_state || safe_peek('joystick') || 0xFF) & 0xFF
        joy_p54 = safe_peek('joy_p54') & 0x3
        p14 = joy_p54 & 0x1
        p15 = (joy_p54 >> 1) & 0x1
        joy_dir = joy & 0xF
        joy_btn = (joy >> 4) & 0xF
        joy_dir_masked = joy_dir | (p14.zero? ? 0x0 : 0xF)
        joy_btn_masked = joy_btn | (p15.zero? ? 0x0 : 0xF)
        poke_input('joy_din', joy_dir_masked & joy_btn_masked)
      end

      def signal_available?(name)
        @signal_presence ||= {}
        return @signal_presence[name] if @signal_presence.key?(name)

        @signal_presence[name] = @sim.has_signal?(name)
      end

      def input_names
        @input_names ||= @sim.input_names
      end

      def requires_manual_clock_enable_drive?
        ClockEnableWaveform.externally_driven?(input_names)
      end

      def debug_state
        @debug_signals ||= begin
          probes = IMPORT_DEBUG_SIGNALS.select { |_, name| signal_available?(name) }
          HANDWRITTEN_DEBUG_SIGNALS.each do |key, name|
            probes[key] ||= name if signal_available?(name)
          end
          probes
        end
        @debug_signals.to_h { |key, name| [key, read_probe(name)] }
      end

      def cpu_state
        {
          pc: program_counter,
          a: safe_peek('gb_core__cpu__debug_acc'),
          f: safe_peek('gb_core__cpu__debug_f'),
          b: safe_peek('gb_core__cpu__debug_b'),
          c: safe_peek('gb_core__cpu__debug_c'),
          d: safe_peek('gb_core__cpu__debug_d'),
          e: safe_peek('gb_core__cpu__debug_e'),
          h: safe_peek('gb_core__cpu__debug_h'),
          l: safe_peek('gb_core__cpu__debug_l'),
          sp: safe_peek('gb_core__cpu__debug_sp'),
          cycles: @cycles,
          halted: halted?,
          simulator_type: simulator_type
        }
      end

      def halted?
        signal_available?('debug_halt_n') ? safe_peek('debug_halt_n').zero? : @halted
      end

      def cycle_count
        @cycles
      end

      def frame_count
        @sim.frame_count
      end

      def close
        @sim.close
      end

      def speaker
        @speaker
      end

      def start_audio
        @speaker.start
      end

      def stop_audio
        @speaker.stop
      end

      private

      def read_probe(name)
        value = @sim.peek(name)
        name == IMPORT_DEBUG_SIGNALS[:gb_core_cpu_pc] ? value & 0xFFFF : value
      end

      def program_counter
        # The bus can be reading operands or I/O while the actual PC is zero.
        [IMPORT_DEBUG_SIGNALS[:gb_core_cpu_pc], HANDWRITTEN_DEBUG_SIGNALS[:gb_core_cpu_pc], 'debug_pc'].each do |name|
          return read_probe(name) if signal_available?(name)
        end
        return 0 unless signal_available?('ext_bus_addr')

        ((safe_peek('ext_bus_a15') & 1) << 15) | (safe_peek('ext_bus_addr') & 0x7FFF)
      end

      def resolve_component_class(hdl_dir:, top: nil)
        HdlLoader.component_class(hdl_dir: hdl_dir, top: top)
      end
      end
    end
  end
end
