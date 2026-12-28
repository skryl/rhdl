# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Command-line tools for compiling and inspecting CIRCT designs',
               dependencies: %w[circt-components circt-diagram circt-import circt-raise circt-sim-gates circt-tui])
