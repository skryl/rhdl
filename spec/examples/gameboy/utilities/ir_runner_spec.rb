# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/gameboy/utilities/runners/headless_runner'
require_relative '../../../../examples/gameboy/utilities/runners/ir_runner'

RSpec.describe RHDL::Examples::GameBoy::IrRunner do
  describe '#cpu_state' do
    let(:runner) { described_class.allocate }
    let(:signals) { { 'ext_bus_a15' => 1, 'ext_bus_addr' => 0x7F0F } }

    before do
      sim = double('compiled simulation', simulator_type: :ir_compiler)
      allow(sim).to receive(:has_signal?) { |name| signals.key?(name) }
      allow(sim).to receive(:peek) { |name| signals.fetch(name) }
      runner.instance_variable_set(:@sim, sim)
      allow(runner).to receive(:safe_peek) { |name| signals.fetch(name, 0) }
    end

    [described_class::IMPORT_DEBUG_SIGNALS.fetch(:gb_core_cpu_pc), 'gb_core__cpu__debug_pc', 'debug_pc'].each do |name|
      it "reports #{name} even at address zero during a data read" do
        signals[name] = 0
        expect(runner.cpu_state[:pc]).to eq(0)
        signals[name] = 0xD3
        expect(runner.cpu_state[:pc]).to eq(0xD3)
      end
    end

    it 'falls back to the full bus address only without a CPU probe' do
      expect(runner.cpu_state[:pc]).to eq(0xFF0F)
    end
  end

  it 'releases the compiled input in headless mode and keeps running' do
    headless = RHDL::Examples::GameBoy::HeadlessRunner.new(mode: :ir, sim: :interpret)
    expect(headless.runner.ir_json.nil?).to be(true)
    expect(headless.sim.ir_json.nil?).to be(true)
    headless.reset
    headless.run_steps(8)
    expect(headless.cycle_count).to eq(8)
    expect(headless.debug_state).to include(
      gb_core_boot_rom_enabled: 1, gb_core_cpu_pc: headless.cpu_state.fetch(:pc),
      gb_core_cpu_di: headless.sim.peek('gb_core__cpu__data_in'),
      video_v_cnt: 0, video_lcdc: 0
    )
  ensure
    headless&.close
  end

  it 'retains the simulator payload for callers requesting a runner directly' do
    runner = described_class.new(backend: :interpret)
    expect(runner.ir_json).to be_a(String)
    expect(runner.ir_json).to equal(runner.sim.ir_json)
    expect(runner.input_names).to match_array(runner.sim.input_names)
  ensure
    runner&.close
  end
end
