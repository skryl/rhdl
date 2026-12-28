# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'RISC-V CPU models, peripherals and assembler',
  dependencies: %w[circt-components]
)
