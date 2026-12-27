# frozen_string_literal: true

require_relative '../apple2/harness'
require 'rhdl/codegen'
require 'rhdl/sim/native/netlist/simulator'

module RHDL
  module Examples
    module MOS6502
      class NetlistRunner < Apple2Harness::Runner
        attr_reader :sim

        def initialize(backend)
          gates = RHDL::Codegen::Netlist::Lower.from_components([CPU.new('cpu')], name: 'mos6502')
          @sim = RHDL::Sim::Native::Netlist::Simulator.new(gates, backend: backend, lanes: 1)
          super(cpu: GateCPU.new(@sim))
        end

        def native?
          @sim.native?
        end

        def simulator_type
          @sim.simulator_type
        end

        # The harness owns the external bus and drives both clock phases.
        # A netlist tick samples every DFF once, on the rising edge only.
        class GateCPU
          def initialize(sim)
            @sim = sim
            @clock = @previous_clock = 0
          end

          def set_input(name, value)
            @clock = value if name == :clk
            @sim.poke("cpu.#{name}", [value])
          end

          def get_output(name)
            bits = @sim.peek("cpu.#{name}")
            return bits unless bits.is_a?(Array)

            bits.each_with_index.sum { |bit, i| (bit & 1) << i }
          end

          def propagate
            if @previous_clock.zero? && @clock == 1
              @sim.tick
            else
              @sim.evaluate
            end
            @previous_clock = @clock
          end
        end
        private_constant :GateCPU
      end
    end
  end
end
