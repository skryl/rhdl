# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/gameboy/utilities/runners/ir_runner'

RSpec.describe 'Game Boy CPU audio bus' do
  it 'maps NR12, NR52, wave RAM and the left DAC through the real SM83', timeout: 240 do
    # This diagnostic executes entirely inside the 256-byte boot window.
    boot = [
      0x3e, 0x80, 0xe0, 0x26,  # power on
      0x3e, 0x10, 0xe0, 0x25,  # route square 1 to the left
      0x3e, 0x20, 0xe0, 0x24,  # left gain 3
      0x3e, 0xf2, 0xe0, 0x12,  # NR12 envelope
      0x3e, 0x80, 0xe0, 0x14,  # trigger, slowest frequency
      0xf0, 0x12, 0x47,        # B = NR12
      0x3e, 0xa5, 0xe0, 0x30,  # store wave RAM byte
      0xf0, 0x26, 0x4f,        # C = NR52, after trigger countdown
      0xf0, 0x30, 0x76         # A = wave RAM, HALT
    ]
    runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile)
    runner.load_boot_rom(boot.fill(0, boot.length...256))
    runner.load_rom(Array.new(32 * 1024, 0))
    runner.reset
    runner.run_steps(512)

    expect(runner.cpu_state).to include(a: 0xa5, b: 0xf2, c: 0xf1)
    expect(runner.peek_output('audio_l')).to eq(224 * 3)
    expect(runner.peek_output('audio_r')).to eq(0)
  ensure
    runner&.close
  end
end
