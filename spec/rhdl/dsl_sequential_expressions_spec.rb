# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/sim/native/ir/simulator'

RSpec.describe 'Sequential case and priority expressions' do
  let(:fixture) do
    choices = { [0, 3] => 19, 1 => 45, default: 66 }.freeze
    stub_const('SequentialSelection', Class.new(RHDL::Sim::SequentialComponent) do
      include RHDL::DSL::Sequential

      input :clk
      input :mode, width: 3
      output :selected, width: 8
      output :priority, width: 8
      output :implicit_zero, width: 8

      sequential clock: :clk do
        selected <= case_of(mode, choices)
      end

      sequential clock: :clk do
        choice = if_chain(width: 8).when_cond(mode == 1, 45).when_cond(mode < 3, 19).else_val(66)
        priority <= choice
        implicit_zero <= if_chain(width: 8).when_cond(mode == 0, choice + 1)
      end
    end)
  end

  let(:outputs) { %i[selected priority implicit_zero] }
  let(:modes) { [0, 1, 2, 3, 7] }
  let(:expected) { [[19, 19, 20], [45, 45, 0], [66, 19, 0], [19, 66, 0], [66, 66, 0]] }

  it 'evaluates grouped cases and the first true condition on each rising edge in Ruby' do
    component = fixture.new
    actual = modes.map do |mode|
      component.set_input(:mode, mode)
      [0, 1].each do |level|
        component.set_input(:clk, level)
        component.propagate
      end
      outputs.map { |name| component.get_output(name) }
    end
    expect(actual).to eq(expected)
  end

  it 'lowers nested and reused expressions to verified MLIR and clocks the same results' do
    design = fixture.to_circt_design
    sim = RHDL::Sim::Native::IR::Simulator.new(design.mlir, backend: :interpreter, input_format: :mlir)
    actual = modes.map do |mode|
      sim.poke('mode', mode)
      sim.poke('clk', 0)
      sim.evaluate
      sim.poke('clk', 1)
      sim.tick
      outputs.map { |name| sim.peek(name.to_s) }
    end
    expect(actual).to eq(expected)
  ensure
    sim&.close
  end
end
