# frozen_string_literal: true

require 'circt/sim'
require 'rhdl/codegen/verilog/sim/verilog_simulator'
require 'rhdl/sim/native/rtl_builder'
require 'rhdl/sim/native/verilog/verilator/runtime'

module CIRCT
  Backends.default.register(:verilator, Sim::Native::RTLBuilder.new(:verilator), capabilities: %i[signals])
end
