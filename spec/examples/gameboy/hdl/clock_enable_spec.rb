# frozen_string_literal: true

require 'spec_helper'
require_relative 'component_clock'
require_relative 'test_cartridge'
require_relative '../../../../examples/gameboy/hdl/gameboy'

RSpec.describe RHDL::Examples::GameBoy::Gameboy, 'CPU clock enables' do
  include_context 'compiled Game Boy board'

  def run_boot(bytes, color:)
    @rom = bytes
    # Exercise the real divider instead of the runner's single-step
    # fast path. Each enabled CPU T-state takes eight or four clocks.
    @board = GameboyComponentClock.new(@runner.sim, nil, :clk_sys)
    @board.tick(reset: 1, speedup: 0, joystick: 0xff, is_gbc: color ? 1 : 0)
    @board.drive(reset: 0)
    yield
  end

  def step
    cpu = @board[:debug_clken]
    @board.tick(boot_rom_do: @rom.fetch(@board[:boot_rom_addr], 0))
    cpu
  end

  def cpu_ticks(count)
    (count * 8 + 16).times do
      count -= step
      return if count.zero?
    end
    raise "CPU stopped with #{count} clocks still required"
  end

  def enables(clocks)
    lcd = cpu = 0
    clocks.times do
      lcd += @board[:lcd_ce]
      cpu += step
    end
    [lcd, cpu]
  end

  it 'latches STAT into IF on the normal divider and can clear IF while LY still matches', timeout: 90 do
    # Select LY=LYC interrupts with the LCD off, then turn it on at LY=0.
    run_boot([0x3e, 0x40, 0xe0, 0x41, 0x3e, 0x91, 0xe0, 0x40,
              0xf0, 0x0f, 0xaf, 0xe0, 0x0f, 0xf0, 0x0f, 0x76], color: false) do
      cpu_ticks(8 + 12 + 8 + 12 + 12)
      expect(@board[:debug_acc] & 2).to eq(2)
      cpu_ticks(4 + 12 + 12)
      expect(@board[:debug_acc] & 2).to eq(0)
    end
  end

  it 'wakes HALT on the serial request with the normal divider', timeout: 120 do
    # Enable only serial in IE. IME stays clear so HALT wakes without
    # vectoring and the program can inspect the request in IF. Clear
    # IE via (HL) before the final HALT to avoid the HALT bug.
    run_boot([0x3e, 0x08, 0xea, 0xff, 0xff, 0x3e, 0x81, 0xe0, 0x02,
              0x76, 0xf0, 0x0f, 0x21, 0xff, 0xff, 0x36, 0, 0x76], color: false) do
      cpu_ticks(8 + 16 + 8 + 12 + 4)
      expect(@board[:debug_halt_n]).to eq(0)
      # The internal link clock shifts one bit every 512 CPU clocks.
      @board.tick(4_000 * 8)
      expect(@board[:debug_pc]).to eq(10)
      cpu_ticks(164)
      expect(@board[:debug_pc]).to eq(18)
      expect(@board[:debug_halt_n]).to eq(0)
      expect(@board[:debug_acc] & 8).to eq(8)
    end
  end

  it 'skips the STOP padding byte and waits for a selected joypad input on DMG', timeout: 90 do
    # Writing KEY1 has no effect on DMG.
    run_boot([0x3e, 1, 0xe0, 0x4d, 0xf0, 0x4d, 0x10, 0, 0x3e, 0x5a, 0x76], color: false) do
      cpu_ticks(8 + 12 + 12)
      expect(@board[:debug_acc]).to eq(0xff)
      cpu_ticks(8)
      expect(@board[:debug_pc]).to eq(8)
      expect(enables(128)).to eq([16, 0])
      expect(@board[:debug_pc]).to eq(8)
      @board.drive(joystick: 0xfe)
      cpu_ticks(8)
      expect(@board[:debug_acc]).to eq(0x5a)
      expect(@board[:debug_pc]).to eq(10)
    end
  end

  it 'consumes the KEY1 request exactly once per STOP, without speeding up the LCD', timeout: 90 do
    run_boot([0x3e, 1, 0xe0, 0x4d, 0xf0, 0x4d, 0x10, 0, 0xf0, 0x4d, 0,
              0x3e, 1, 0xe0, 0x4d, 0x10, 0, 0xf0, 0x4d, 0x76], color: true) do
      cpu_ticks(8 + 12 + 12)
      expect(@board[:debug_acc]).to eq(0x7f) # normal, prepared
      cpu_ticks(8)
      expect(@board[:debug_pc]).to eq(8)
      expect(enables(64)).to eq([8, 16])
      expect(@board[:debug_acc]).to eq(0xfe) # double, cleared
      expect(@board[:debug_pc]).to eq(11)
      cpu_ticks(8 + 12 + 8)
      expect(enables(96)).to eq([12, 12])
      expect(@board[:debug_acc]).to eq(0x7e) # normal, cleared
      expect(@board[:debug_pc]).to eq(19)
    end
  end
end
