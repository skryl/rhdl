# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Repeatable pin-level test vectors for CIRCT simulation sessions',
               dependencies: %w[circt-sim])
