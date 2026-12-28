# frozen_string_literal: true

require 'circt/namespace'
require 'rhdl/dsl'
require 'rhdl/support/inflections'
require 'circt/core' unless RHDL.minimal_runtime?
require 'rhdl/dsl/codegen'
require 'rhdl/sim'
require 'rhdl/examples'

module RHDL
  class Component
    include DSL
    include DSL::Behavior
  end
end

module CIRCT
  DSL = RHDL::DSL
  Component = Sim::Component
  SequentialComponent = Sim::SequentialComponent
end
