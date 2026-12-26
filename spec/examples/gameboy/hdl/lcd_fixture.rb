# frozen_string_literal: true

RSpec.shared_context 'Game Boy LCD stripe firmware' do
  # A self-contained boot program avoids waiting for the scrolling logo.
  # The PPU holds lcd_clkena high across all 160 pixels in each scanline.
  let(:stripe_boot_rom) do
    program = [
      0x21, 0x00, 0x80, # LD HL,$8000 (tile zero)
      0x06, 0x10,       # LD B,16
      0x3e, 0x55,       # LD A,$55 (alternate colors zero and three)
      0x22, 0x05,       # LD (HL+),A / DEC B
      0x20, 0xfc,       # JR NZ, -4
      0x3e, 0xe6, 0xe0, 0x47, # map to shades 2 and 3
      0x3e, 0x91, 0xe0, 0x40, # turn on LCD and background
      0xc3, 0xfc, 0x00  # JP $00FC
    ]
    # LD A,1 / LDH ($50),A unmaps the boot ROM at $0100.
    program.pack('C*').ljust(252, "\0") + [0x3e, 1, 0xe0, 0x50].pack('C*')
  end

  let(:loop_cartridge) do
    # JR -2 alternates opcode/operand reads with an idle machine cycle.
    "\0".b * 0x100 + [0x18, 0xfe].pack('C*').ljust(32_768 - 0x100, "\0")
  end
end
