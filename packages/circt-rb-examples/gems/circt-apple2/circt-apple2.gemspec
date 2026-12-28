# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'Apple II system and peripheral models',
  dependencies: %w[circt-components]
)
