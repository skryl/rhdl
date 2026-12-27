# frozen_string_literal: true

require 'digest'
require 'spec_helper'
require_relative '../../../../examples/mos6502/utilities/runners/netlist_runner'

RSpec.describe 'Apple ][ dead test ROM on the compiled MOS6502 netlist', timeout: 240 do
  before(:context) do
    # CI supplies the v1.0.1 image. Local specs never download a ROM.
    path = ENV.fetch('RHDL_APPLE2_DEADTEST_ROM') do
      fixture = File.join(__dir__, 'fixtures', 'apple2', 'apple2dead.bin')
      skip 'Set RHDL_APPLE2_DEADTEST_ROM to apple2dead.bin v1.0.1' unless File.file?(fixture)

      fixture
    end
    rom = File.binread(path)
    expect(Digest::SHA256.hexdigest(rom)).to eq('b335049f0362880212e2a618fa688c6dcf950da89ec5dd0438404f7b413055ab')

    # Observe one uninterrupted diagnostic boot at the original deadlines.
    runner = RHDL::Examples::MOS6502::NetlistRunner.new(:compiler)
    expect(runner.native?).to be(true)
    runner.load_rom(rom, base_addr: 0xF800)
    runner.reset
    runner.run_steps(50_000)
    @speaker_toggles = runner.bus.speaker_toggles
    runner.run_steps(30_000)
    @text_switch = runner.bus.soft_switch_accessed?(0xC051)
    @text_mode = runner.bus.video[:text]
    runner.run_steps(40_000)
    @text_page_written = runner.bus.text_page_written?
  ensure
    runner&.sim&.close
  end

  it 'beeps the speaker after reset' do
    expect(@speaker_toggles).to be > 0
  end

  it 'enters text mode via soft switches' do
    expect(@text_switch).to be(true)
    expect(@text_mode).to be(true)
  end

  it 'writes to text page memory' do
    expect(@text_page_written).to be(true)
  end
end
