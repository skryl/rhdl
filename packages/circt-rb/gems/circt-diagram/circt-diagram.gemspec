# frozen_string_literal: true

require_relative '../../gem_spec'

CirctGem.build(__FILE__,
               summary: 'Component graphs and SVG renderers for Ruby hardware designs',
               dependencies: %w[circt-dsl circt-synth])
