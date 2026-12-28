# frozen_string_literal: true

require 'circt/sim'
require 'rhdl/sim/native/rtl_builder'
require 'rhdl/sim/native/mlir/arcilator/runtime'

module CIRCT
  Backends.default.register(:arcilator, Sim::Native::RTLBuilder.new(:arcilator), capabilities: %i[signals])
end
