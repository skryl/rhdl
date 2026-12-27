# frozen_string_literal: true

# Small reset program for synthetic CPU and peripheral tests. The gameplay
# regression loads the complete, unmodified DMG firmware separately.
module GameBoyTestCartridge
  RESET_PROGRAM = ([
    0x31, 0xFE, 0xFF,       # LD SP,$FFFE
    0x3E, 0x91, 0xE0, 0x40, # Enable the LCD so LY and VBlank are active
    0x3E, 0x00,             # LD A,$00
    0xC3, 0xFE, 0x00        # JP $00FE
  ].pack('C*').ljust(0xFE, "\0") + "\xE0\x50".b).freeze # LDH [$FF50],A

  def boot_test_cartridge(runner, rom)
    runner.load_boot_rom(RESET_PROGRAM)
    runner.load_rom(rom)
    runner.reset
    runner.run_steps(68) # 12 + 8 + 12 + 8 + 16 + 12 T-cycles
    expect(runner.cpu_state.fetch(:pc)).to eq(0x0100)
    expect(runner.debug_state.fetch(:gb_core_boot_rom_enabled)).to eq(0)
  end
end
