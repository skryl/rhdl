# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'SPARC64 RTL importer and component loader',
  dependencies: %w[circt]
)
