# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Parallel gate-level simulation for synthesized CIRCT designs',
               dependencies: %w[circt-sim circt-synth],
               native: :netlist)
