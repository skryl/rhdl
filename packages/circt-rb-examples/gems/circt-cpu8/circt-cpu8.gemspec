# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'Educational 8-bit CPU and simulation harness',
  dependencies: %w[circt-components]
)
