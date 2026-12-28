# frozen_string_literal: true

require 'circt/dsl'
require 'circt/synth'
require 'rhdl/codegen/schematic/schematic'
require 'rhdl/diagram'

RHDL::Sim::Component.include(RHDL::Diagram::Methods)

module CIRCT
  Diagram = RHDL::Diagram
end
