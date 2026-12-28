# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'SystemVerilog, Verilog, VHDL and mixed-source import for CIRCT',
               dependencies: %w[circt-core])
