# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Ruby frontend, compiler and simulation backends for CIRCT',
               dependencies: %w[circt-core circt-import circt-raise circt-synth circt-dsl circt-components circt-sim circt-sim-rust circt-sim-arcilator circt-sim-verilator circt-sim-gates circt-test circt-debug circt-diagram circt-tui circt-cli])
