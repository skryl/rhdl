# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'Game Boy hardware model and HDL loader',
  dependencies: %w[circt-components]
)
