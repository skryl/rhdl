# frozen_string_literal: true

require 'spec_helper'
require_relative '../lcd_fixture'
require_relative '../../../../../examples/gameboy/utilities/runners/headless_runner'

RSpec.describe 'Handwritten Game Boy LCD scanout', slow: true do
  include_context 'Game Boy LCD stripe firmware'

  it 'boots through the cartridge and clocks every pixel on consecutive frames', timeout: 240 do
    board = RHDL::Examples::GameBoy::HeadlessRunner.new(mode: :ir, sim: :compile)
    board.load_boot_rom(stripe_boot_rom)
    board.load_rom(loop_cartridge)
    board.reset

    # The handwritten board uses one DMG dot per host step here.
    2.times do |frame|
      board.run_steps(456 * 154)
      expect(board.frame_count).to eq(frame + 1)
      expect(board.cpu_state.fetch(:pc)).to be_between(0x100, 0x102)
      expect(board.read_framebuffer).to eq(Array.new(144) { [2, 3] * 80 })
    end
  ensure
    board&.close
  end
end
