# frozen_string_literal: true

require 'spec_helper'

# A randomly ordered example can trigger a cold whole-chip HDL or Rust build.
RSpec.describe 'SPARC64 integration runner contract', slow: true, timeout: 3600 do
  include Sparc64IntegrationSupport

  it 'defines the benchmark and memory ABI constants for the integration suite' do
    expect(sparc64_benchmark_names).to eq(%i[prime_sieve mandelbrot game_of_life])
    expect(Sparc64IntegrationSupport::MAILBOX_STATUS_ADDR).to eq(0x0000_0000_0000_1000)
    expect(Sparc64IntegrationSupport::MAILBOX_VALUE_ADDR).to eq(0x0000_0000_0000_1008)
    expect(Sparc64IntegrationSupport::PROGRAM_BASE).to eq(0x0001_0000)
    expect(Sparc64IntegrationSupport::STACK_TOP).to eq(0x0002_0000)
  end

  it 'defines HeadlessRunner' do
    expect(sparc64_headless_runner_class).to eq(RHDL::Examples::SPARC64::HeadlessRunner)
  end

  it 'loads all three concrete runtime backends' do
    sparc64_headless_runner_class
    [RHDL::Examples::SPARC64::IrRunner, RHDL::Examples::SPARC64::VerilatorRunner,
     RHDL::Examples::SPARC64::ArcilatorRunner].each do |backend|
      expect(backend.instance_methods).to include(*Sparc64IntegrationSupport::REQUIRED_BACKEND_METHODS)
    end
  end

  %i[staged_verilog_verilator staged_verilog_arcilator].each do |artifact|
    it "traces the actual Wishbone ports through #{artifact}" do
      skip_unless_program_toolchain!
      runner = build_parity_runner(artifact: artifact)
      expect_runner_contract!(runner)
      expect(runner.sim).to equal(runner.runner.sim)
      expect(runner.sim.runner_kind).to eq(:sparc64)
      expect(runner.trace_supported?).to be(true)
      runner.load_benchmark(:prime_sieve)
      runner.trace_all_signals
      runner.trace_start
      runner.trace_capture
      expect(runner.sim.poke('wbm_addr_o', 1)).to be(false)
      data_index = runner.sim.get_signal_idx('wbm_data_i')
      word = 0xFEDC_BA98_0123_4567
      expect(runner.sim.poke('wbm_data_i', word)).to be(true)
      expect(runner.sim.peek_by_idx(data_index)).to eq(word)
      runner.trace_capture
      expect(runner.sim.poke_by_idx(data_index, word ^ 1)).to be(true)
      expect(runner.sim.peek('wbm_data_i')).to eq(word ^ 1)
      runner.trace_capture
      runner.sim.poke('wbm_data_i', 0)
      runner.run_until_complete(max_cycles: 1_000)
      runner.trace_capture
      runner.trace_stop

      expect(runner.trace_change_count).to be_positive
      vcd = runner.trace_to_vcd
      expect(vcd).to include('$timescale', "b#{word.to_s(2)} ", "b#{(word ^ 1).to_s(2)} ")
      expect(vcd).to match(/\$var \w+ 64 \S+ wbm_addr_o /)
      expect(vcd).to match(/\$var \w+ 64 \S+ wbm_data_i /)
    end
  end

  it 'requires the headless integration contract methods' do
    runner = build_headless_runner(mode: :ir, sim: :compile)
    expect_runner_contract!(runner)
  end

  it 'requires run_until_complete to return the startup/parity bookkeeping keys' do
    runner = build_headless_runner(mode: :ir, sim: :compile)
    expect_runner_contract!(runner)

    runner.load_benchmark(:prime_sieve)
    result = normalize_run_result(runner.run_until_complete(max_cycles: 1_000))

    missing = Sparc64IntegrationSupport::REQUIRED_RUN_RESULT_KEYS.reject { |key| result.key?(key) }
    expect(missing).to eq([])
  end

  it 'requires acknowledged Wishbone events to expose the full parity shape' do
    runner = build_headless_runner(mode: :ir, sim: :compile)
    expect_runner_contract!(runner)

    runner.load_benchmark(:prime_sieve)
    runner.run_until_complete(max_cycles: 1_000)
    trace = normalize_wishbone_trace(runner.wishbone_trace)
    expect(trace).not_to be_empty

    missing = Sparc64IntegrationSupport::REQUIRED_EVENT_KEYS.reject { |key| trace.first.key?(key) }
    expect(missing).to eq([])
  end
end
