# frozen_string_literal: true

require_relative '../../gem_spec'

CirctExamplesGem.build(
  __FILE__,
  summary: 'Ruby hardware examples for CIRCT',
  dependencies: %w[circt-dsl circt-cpu8 circt-mos6502 circt-apple2 circt-gameboy circt-riscv circt-ao486 circt-sparc64]
)
