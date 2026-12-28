# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'CIRCT simulation with the Rust interpreter, JIT and native compiler',
               dependencies: %w[circt-sim],
               native: :ir)
