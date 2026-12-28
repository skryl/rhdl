# RHDL HDL Module
# Hardware Description Language with simulation support

require 'circt/dsl'

# Base class aliases for HDL component definitions
module RHDL
  module HDL
    Component = Sim::Component
    SequentialComponent = Sim::SequentialComponent
  end
end

require_relative 'hdl/gates'
require_relative 'hdl/sequential'
require_relative 'hdl/arithmetic'
require_relative 'hdl/combinational'
require_relative 'hdl/memory'

module RHDL
  module HDL
    # Convenience method to create a simulator with components
    def self.simulator(&block)
      sim = RHDL::Sim::Simulator.new
      block.call(sim) if block_given?
      sim
    end

    # Create a debug simulator with TUI support
    def self.debug_simulator(&block)
      require 'circt/debug'
      sim = RHDL::Debug::DebugSimulator.new
      block.call(sim) if block_given?
      sim
    end

    # Launch the TUI for a simulator
    def self.tui(simulator = nil)
      require 'circt/tui'
      RHDL::TUI::SimulatorTUI.new(simulator)
    end

    # Create an HDL CPU instance
    def self.cpu(name = nil)
      require 'circt/examples/cpu8'
      CPU::Harness.new(name)
    end
  end
end
