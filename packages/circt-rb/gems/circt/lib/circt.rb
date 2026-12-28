# frozen_string_literal: true

require 'circt/namespace'
require 'circt/dsl'

unless RHDL.minimal_runtime?
  require 'circt/core'
  require 'circt/import'
  require 'circt/raise'
  require 'circt/synth'
  require 'circt/components'
  require 'circt/sim'
  require 'circt/sim/rust'
  require 'circt/sim/arcilator'
  require 'circt/sim/verilator'
  require 'circt/sim/gates'
  require 'circt/test'
  require 'circt/debug'
  require 'circt/diagram'
  require 'circt/tui'
  require 'circt/cli'
end
