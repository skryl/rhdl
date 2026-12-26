# frozen_string_literal: true

require 'spec_helper'
require_relative './headless_runtime_support'

RSpec.describe 'Imported Game Boy LCD pixel sampling', slow: true do
  include GameboyImportHeadlessRuntimeSupport

  # A self-contained boot program avoids waiting for the scrolling logo.
  # The PPU holds lcd_clkena high across all 160 pixels in each scanline.
  let(:stripe_boot_rom) do
    [
      0x21, 0x00, 0x80, # LD HL,$8000 (tile zero)
      0x06, 0x10,       # LD B,16
      0x3e, 0x55,       # LD A,$55 (alternate colors zero and three)
      0x22, 0x05,       # LD (HL+),A / DEC B
      0x20, 0xfc,       # JR NZ, -4
      0x3e, 0xe6, 0xe0, 0x47, # map to shades 2 and 3
      0x3e, 0x91, 0xe0, 0x40, # turn on LCD and background
      0x18, 0xfe        # JR -2
    ].pack('C*').ljust(256, "\0")
  end

  def expect_stripes(out_dir, legs)
    legs.each do |leg|
      with_headless_runner(leg: leg, out_dir: out_dir) do |headless|
        headless.load_boot_rom(stripe_boot_rom)
        headless.load_rom("\0" * 32_768)
        headless.reset
        headless.run_steps(1_200_000)
        expect(headless.frame_count).to eq(2), "frame count for #{leg}"
        pixels = headless.read_framebuffer
        expect(pixels.length).to eq(144), "row count for #{leg}"
        pixels.each_with_index do |line, row|
          expect(line).to eq([2, 3] * 80), "#{leg} row #{row} was not the expected stripe pattern"
        end
      end
    end
  end

  it 'draws alternating pixels on every row in staged, normalized, raised and Arcilator models', timeout: 3600 do
    require_reference_tree!
    %w[ghdl circt-verilog verilator].each { |tool| require_tool!(tool) }
    require_arcilator_aot_toolchain!
    out_dir, workspace = stable_import_dirs('gameboy_lcd_parity')
    import_gameboy!(out_dir: out_dir, workspace: workspace, emit_runtime_json: false)
    expect_stripes(out_dir, %i[staged normalized raised arcilator])
  end

  # A blank LCD during the standard boot sequence can hide pixel errors
  # even when all models agree on the frame hash.
  it 'draws every pixel through the saved CIRCT core and native compiler', timeout: 3600 do
    require_reference_tree!
    %w[ghdl circt-verilog].each { |tool| require_tool!(tool) }
    require_arcilator_aot_toolchain!
    require_ir_compiler!
    out_dir, workspace = stable_import_dirs('gameboy_core_lcd_parity')
    import_gameboy!(out_dir: out_dir, workspace: workspace)
    expect_stripes(out_dir, %i[arcilator_core ir])
  end
end
