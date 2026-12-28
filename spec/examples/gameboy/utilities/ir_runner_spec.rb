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

    it 'reads only the PC from the packed T80 state and keeps the live bus byte' do
      signals['gb_core__cpu__u0__ireg_savestate_t80_1__din'] = (1 << 61) | 0x00D3
      signals['gb_core__cpu__DI'] = 0xFE
      signals['gb_core__cpu__u0__di'] = 0x21
      signals['gb_core__cpu__u0__mcode__ir'] = 0x18
      expect(runner.cpu_state[:pc]).to eq(0x00D3)
      expect(runner.debug_state).to include(gb_core_cpu_pc: 0x00D3, gb_core_cpu_di: 0xFE, gb_core_cpu_ir: 0x18)
    end

    it 'falls back to the full bus address only without a CPU probe' do
      expect(runner.cpu_state[:pc]).to eq(0xFF0F)
    end
  end

  # This integration check includes a fresh full-board compile.
  it 'releases the compiled input in headless mode and keeps running', timeout: 60 do
    headless = RHDL::Examples::GameBoy::HeadlessRunner.new(mode: :ir, sim: :interpret)
    expect(headless.runner.plan_bytes).to be_nil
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

  describe 'precompiled handwritten board' do
    it 'rejects a payload combined with any explicit source selector' do
      [{ hdl_dir: 'examples/gameboy/import' }, { top: 'Gameboy' }].each do |selector|
        expect { described_class.new(ir_json: '{}', **selector) }
          .to raise_error(ArgumentError, /ir_json.*hdl_dir.*top/)
      end
    end

    it 'rejects a runtime payload for a different design' do
      payload = RHDL::HDL::FullAdder.to_circt_runtime_json.freeze
      expect { described_class.new(ir_json: payload) }.to raise_error(ArgumentError, /Game Boy/)
    end

    context 'with a complete runtime payload' do
      before(:context) { @compiled = described_class.new(backend: :interpret) }
      after(:context) { @compiled&.close }

      it 'retains the simulator payload for callers requesting a runner directly' do
        expect(@compiled.plan_bytes).to start_with('RHDP')
        expect(@compiled.plan_bytes).to equal(@compiled.sim.plan_bytes)
        expect(@compiled.ir_json).to be_nil
        expect(@compiled.input_names).to match_array(@compiled.sim.input_names)
      end

      it 'runs without the compiler and gives each simulator its own state' do
        path = ENV['PATH']
        payload = @compiled.plan_bytes.freeze
        ENV['PATH'] = ''
        expect { RHDL::Codegen::CIRCT::Verifier.identity }.to raise_error(RuntimeError, /circt-opt/)
        first = described_class.new(plan: payload)
        second = described_class.new(plan: payload, retain_ir_json: false)
        expect(first.plan_bytes).to equal(payload)
        expect(second.plan_bytes).to be_nil

        # LD A,$5A / LDH [$FF80],A / HALT. The second board has seen no writes.
        first.load_boot_rom([0x3e, 0x5a, 0xe0, 0x80, 0x76].pack('C*').ljust(256, "\0"))
        first.reset
        first.run_steps(28)
        expect(first.cpu_state).to include(a: 0x5a, halted: true)
        expect(first.read(0xff80)).to eq(0x5a)
        expect(second.read(0xff80)).to eq(0)
        expect(second.cycle_count).to eq(0)
      ensure
        ENV['PATH'] = path
        first&.close
        second&.close
      end
    end
  end
end
