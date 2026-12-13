# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/gameboy/utilities/runners/headless_runner'
require_relative '../../../../examples/gameboy/utilities/runners/ir_runner'

RSpec.describe RHDL::Examples::GameBoy::IrRunner do
  it 'releases the compiled input in headless mode and keeps running' do
    headless = RHDL::Examples::GameBoy::HeadlessRunner.new(mode: :ir, sim: :interpret)
    expect(headless.runner.ir_json.nil?).to be(true)
    expect(headless.sim.ir_json.nil?).to be(true)
    headless.reset
    headless.run_steps(8)
    expect(headless.cycle_count).to eq(8)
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
