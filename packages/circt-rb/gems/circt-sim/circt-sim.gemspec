# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Plugin registry, reusable models and signal-level simulation sessions',
               dependencies: %w[circt-core],
               native: :abi,
               external: { 'fiddle' => '~> 1.1.1' })
