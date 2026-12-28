# frozen_string_literal: true

require 'circt/dsl'

module CIRCT::Examples
  {
    CPU8: 'cpu8',
    MOS6502: 'mos6502',
    Apple2: 'apple2',
    GameBoy: 'gameboy',
    RISCV: 'riscv',
    AO486: 'ao486',
    SPARC64: 'sparc64'
  }.each do |namespace, board|
    path = "circt/examples/#{board}"
    # An importer or a legacy component can define the namespace before
    # the full board loads. Ruby cannot autoload an existing constant.
    if const_defined?(namespace, false)
      require path
    else
      autoload namespace, path
    end
  end
end
