# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'MOS 6502 CPU, assembler and simulation harness',
  dependencies: %w[circt-components]
)
