# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'SPARC64 integration runner contract', slow: true, timeout: 900 do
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
