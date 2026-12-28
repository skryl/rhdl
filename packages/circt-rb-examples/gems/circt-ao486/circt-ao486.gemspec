# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'AO486 Verilog system and CPU importers',
  dependencies: %w[circt]
)
