# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Compile and simulate CIRCT designs with Arcilator',
               dependencies: %w[circt-sim])
