# frozen_string_literal: true

require 'spec_helper'
require_relative './headless_runtime_support'
require_relative '../hdl/lcd_fixture'

RSpec.describe 'Imported Game Boy LCD pixel sampling', slow: true do
  include GameboyImportHeadlessRuntimeSupport

  include_context 'Game Boy LCD stripe firmware'

  def expect_stripes(sources, legs)
    legs.each do |leg|
      with_headless_runner(leg: leg, out_dir: sources.fetch(leg)) do |headless|
        headless.load_boot_rom(stripe_boot_rom)
        headless.load_rom(loop_cartridge)
        headless.reset
        headless.run_steps(39_996)
        expect(headless.debug_state).to include(
          gb_core_boot_rom_enabled: 0, gb_core_cpu_addr: 0x101,
          gb_core_cpu_rd_n: 0, gb_core_cpu_di: 0xfe
        ), "#{leg} did not read the branch offset from the cartridge"
        headless.run_steps(1_200_000 - headless.cycle_count)
        expect(headless.debug_state).to include(
          gb_core_cpu_rd_n: 1, gb_core_cpu_wr_n: 1, gb_core_cpu_di: 0xff
        ), "#{leg} held cartridge data on the idle bus"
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
    sources = import_runtime_sources!('gameboy_lcd_parity', emit_runtime_json: false)
    expect_stripes(sources, %i[staged normalized raised arcilator])
  end

  # A blank LCD during the standard boot sequence can hide pixel errors
  # even when all models agree on the frame hash.
  it 'draws every pixel through the saved CIRCT core and native compiler', timeout: 3600 do
    require_reference_tree!
    %w[ghdl circt-verilog].each { |tool| require_tool!(tool) }
    require_arcilator_aot_toolchain!
    require_ir_compiler!
    sources = import_runtime_sources!('gameboy_core_lcd_parity')
    expect_stripes(sources, %i[arcilator_core ir])
  end
end
