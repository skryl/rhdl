# frozen_string_literal: true

require 'json'
require 'rhdl/codegen'
require 'rhdl/sim/native/ir/simulator'
require_relative '../clock_enable_waveform'

module RHDL
  module Examples
    module GameBoy
      module Import
        # Use the same verified compilation for classes and imported designs.
        # Precompiled JSON goes directly to the simulator, including its ports.
        class IrRunner
          SCREEN_WIDTH = 160
          SCREEN_HEIGHT = 144
          attr_reader :cycles, :backend, :top_name

          def initialize(component_class: nil, mlir: nil, runtime_json: nil, top: 'gb', backend: :compile)
            @backend = backend
            @top_name = top.to_s
            if [component_class, mlir, runtime_json].compact.size != 1
              raise ArgumentError, 'Provide exactly one of component_class, mlir, or runtime_json'
            end

            design = if component_class
                       component_class.to_circt_design(top_name: @top_name)
                     elsif mlir
                       RHDL::Codegen::CIRCT::Design.from_mlir(mlir, top: @top_name)
                     end
            payload = RHDL::Sim::Native::IR.sim_json(design || runtime_json, backend: backend)
            design = nil
            trim_ruby_heap! if mlir

            @sim = RHDL::Sim::Native::IR::Simulator.new(
              payload,
              backend: backend,
              retain_ir_json: false,
              trim_batched_gameboy_state: true
            )
            @use_batched = @sim.native? && @sim.gameboy_mode?
            @input_ports = @sim.input_names
            @output_ports = @sim.output_names
            @port_lookup = (@input_ports + @output_ports).each_with_object({}) do |name, acc|
              acc[name] = name
              acc[name.downcase] ||= name
            end
            @signal_lookup = (@input_ports + @output_ports).each_with_object({}) do |name, acc|
              acc[name] = name
              acc[name.downcase] ||= name
            end
            @signal_index_cache = {}
            @cycles = 0
            @rom = []
            @clock_enable_phase = 0
            initialize_inputs
          end

          def load_rom(bytes)
            bytes = bytes.bytes if bytes.is_a?(String)
            @rom = bytes.dup
            @sim.load_rom(bytes) if @use_batched
          end

          def reset
            @clock_enable_phase = 0
            if @use_batched
              poke(%w[reset], 1)
              @sim.run_gb_cycles(1)
              poke(%w[reset], 0)
              @sim.reset_lcd_state if @sim.respond_to?(:reset_lcd_state)
            else
              poke(:reset, 1)
              run_cycles(10)
              poke(:reset, 0)
              run_cycles(100)
            end
            poke(%w[joystick], 0xFF)
            @cycles = 0
          end

          def run_steps(steps)
            if @use_batched
              result = @sim.run_gb_cycles(steps.to_i)
              @cycles += result[:cycles_run].to_i
            else
              steps.to_i.times do
                run_machine_cycle
                @cycles += 1
              end
            end
          end

          def cycle_count
            @cycles
          end

          def native?
            @sim.native?
          end

          def simulator_type
            @sim.simulator_type
          end

          def peek(name)
            signal = resolve_signal_name(name)
            return 0 unless signal

            @sim.peek(signal)
          rescue StandardError
            0
          end

          def snapshot(signal_names)
            Array(signal_names).each_with_object({}) do |name, acc|
              acc[name.to_s] = peek(name)
            end
          end

          def signal_available?(name_or_candidates)
            !resolve_signal_name(name_or_candidates).nil?
          end

          def signal_index(name_or_candidates)
            signal = resolve_signal_name(name_or_candidates)
            return nil if signal.nil?
            return nil unless @sim.respond_to?(:get_signal_idx)

            @signal_index_cache.fetch(signal) do
              @signal_index_cache[signal] = @sim.get_signal_idx(signal)
            end
          rescue StandardError
            nil
          end

          def peek_index(idx)
            return 0 if idx.nil?
            return 0 unless @sim.respond_to?(:peek_by_idx)

            @sim.peek_by_idx(idx)
          rescue StandardError
            0
          end

          def input_ports
            @input_ports.dup
          end

          def output_ports
            @output_ports.dup
          end

          def read_framebuffer
            return Array.new(SCREEN_HEIGHT) { Array.new(SCREEN_WIDTH, 0) } unless @sim.respond_to?(:read_framebuffer)
            return Array.new(SCREEN_HEIGHT) { Array.new(SCREEN_WIDTH, 0) } unless @sim.gameboy_mode?

            flat = @sim.read_framebuffer
            Array.new(SCREEN_HEIGHT) do |y|
              Array.new(SCREEN_WIDTH) do |x|
                flat[y * SCREEN_WIDTH + x] || 0
              end
            end
          rescue StandardError
            Array.new(SCREEN_HEIGHT) { Array.new(SCREEN_WIDTH, 0) }
          end

          def frame_count
            return 0 unless @sim.respond_to?(:frame_count)
            return 0 unless @sim.gameboy_mode?

            @sim.frame_count.to_i
          rescue StandardError
            0
          end

          def close
            return false unless defined?(@sim) && @sim

            sim = @sim
            @sim = nil
            sim.close if sim.respond_to?(:close)
            @rom = [].freeze
            @input_ports = [].freeze
            @output_ports = [].freeze
            @port_lookup = {}
            @signal_lookup = {}
            @signal_index_cache = {}
            true
          end

          private

          def initialize_inputs
            @input_ports.each { |name| @sim.poke(name, 0) }
            @clock_enable_phase = 0
            poke(%w[clk_sys], 0)
            poke(%w[joystick], 0xFF)
            poke(%w[cart_oe], 1)
            unless @use_batched
              drive_clock_enable_inputs(falling_edge: false)
              @sim.evaluate
            end
          end

          def run_machine_cycle
            4.times { run_clock_cycle }
          end

          def run_clock_cycle
            poke(%w[clk_sys], 0)
            drive_clock_enable_inputs(falling_edge: false)
            @sim.evaluate
            handle_memory_access

            drive_clock_enable_inputs(falling_edge: false)
            poke(%w[clk_sys], 1)
            @sim.tick
            @clock_enable_phase = RHDL::Examples::GameBoy::ClockEnableWaveform.advance_phase(@clock_enable_phase)
          end

          def run_cycles(steps)
            steps.to_i.times { run_clock_cycle }
          end
          def handle_memory_access
            cart_rd = peek(%w[cart_rd])
            return unless cart_rd == 1

            addr = peek(%w[ext_bus_addr])
            a15 = peek(%w[ext_bus_a15])
            full_addr = ((a15 & 0x1) << 15) | (addr & 0x7FFF)
            poke(%w[cart_do], read_rom(full_addr))
          end

          def read_rom(addr)
            @rom[addr & 0xFFFF] || 0
          end

          def poke(candidates, value = nil)
            if candidates.is_a?(Array)
              port = resolve_port_name(candidates)
              return if port.nil?

              @sim.poke(port, value || 0)
              return
            end

            port = resolve_port_name(candidates)
            return if port.nil?

            @sim.poke(port, value || 0)
          end

          def resolve_port_name(name_or_candidates)
            candidates = Array(name_or_candidates).map(&:to_s)
            candidates.each do |candidate|
              resolved = @port_lookup[candidate] || @port_lookup[candidate.downcase]
              return resolved if resolved

              next unless @sim.respond_to?(:has_signal?) && @sim.has_signal?(candidate)

              @port_lookup[candidate] = candidate
              @port_lookup[candidate.downcase] ||= candidate
              return candidate
            end

            nil
          end

          def resolve_signal_name(name_or_candidates)
            candidates = Array(name_or_candidates).map(&:to_s)
            candidates.each do |candidate|
              resolved = @signal_lookup[candidate] || @signal_lookup[candidate.downcase]
              return resolved if resolved

              next unless @sim.respond_to?(:has_signal?) && @sim.has_signal?(candidate)

              @signal_lookup[candidate] = candidate
              @signal_lookup[candidate.downcase] ||= candidate
              return candidate
            end

            nil
          end

          def drive_clock_enable_inputs(falling_edge:)
            values = RHDL::Examples::GameBoy::ClockEnableWaveform.values_for_phase(@clock_enable_phase)
            poke(%w[ce], values[:ce])
            poke(%w[ce_n], values[:ce_n])
            poke(%w[ce_2x], values[:ce_2x])
          end

          def trim_ruby_heap!
            GC.start(full_mark: true, immediate_sweep: true)
            GC.compact if GC.respond_to?(:compact)
          end
        end
      end
    end
  end
end
