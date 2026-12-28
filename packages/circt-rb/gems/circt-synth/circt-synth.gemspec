# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'CIRCT hardware lowering and gate-level netlist synthesis',
               dependencies: %w[circt-core])
