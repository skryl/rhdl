# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../support/synth_memory'

RSpec.describe 'CIRCT netlist clocks' do
  def lower(component)
    ir = RHDL::Codegen::Netlist::Lower.from_components([component.new('dut')], name: 'clock_test')
    RHDL::Codegen::Netlist::IR.from_json(ir.to_json)
  end

  def simulator(component, backend)
    ir = lower(component)
    return RHDL::Sim::Native::Netlist::RubySimulator.new(ir, lanes: 2) if backend == :ruby

    RHDL::Sim::Native::Netlist::Simulator.new(ir, backend: backend, lanes: 2, simd: :scalar)
  end

  def bus(sim, name, lane = 0)
    Array(sim.peek("dut.#{name}")).each_with_index.sum { |word, bit| word[lane] << bit }
  end

  let(:dual_clock) do
    stub_const('IndependentClockRam', Class.new(RHDL::Sim::Component) do
      include RHDL::DSL::Memory

      input :a
      input :b
      input :we
      input :addr
      input :first, width: 8
      input :second, width: 8
      output :value, width: 8
      output :sample, width: 8
      memory :words, depth: 2, width: 8
      sync_write :words, clock: :a, addr: :addr, enable: :we, data: :first
      sync_write :words, clock: :b, addr: :addr, enable: :we, data: :second
      async_read :value, from: :words, addr: :addr
      sync_read :sample, from: :words, addr: :addr, clock: :b
    end)
  end

  it 'preserves independent write clocks and read-before-write in structure Verilog',
     if: HdlToolchain.iverilog_available? do
    inputs = { we: 1, addr: 0, first: 0xA1, second: 0xB1 }
    vectors = [[0, 0], [1, 0], [1, 1], [0, 0], [1, 1]].map do |a, b|
      { inputs: inputs.merge(a: a, b: b) }
    end
    vectors.last[:inputs][:second] = 0xB2
    result = NetlistHelper.run_structure_simulation(lower(dual_clock), vectors, base_dir: 'tmp/iverilog/independent_ram')
    expect(result[:success]).to be(true), result[:error]
    expect(result[:results].map { |out| out.values_at(:value, :sample) }).to eq(
      [[0, 0], [0xA1, 0], [0xB1, 0xA1], [0xB1, 0xA1], [0xB2, 0xB1]]
    )
  end

  %i[ruby interpreter jit compiler].each do |backend|
    context "with #{backend}" do
      it 'samples the updated word on a derived rising edge and holds while high' do
        sim = simulator(RHDL::SpecFixtures::DerivedMemory, backend)
        sim.poke('dut.we', 3)
        sim.poke('dut.d', [0x42, 0x35])
        sim.poke('dut.clk', 0)
        sim.evaluate
        sim.poke('dut.clk', 1)
        sim.tick
        expect([bus(sim, :q, 0), bus(sim, :q, 1)]).to eq([0x42, 0])
        sim.poke('dut.d', [0x77, 0x61])
        sim.poke('dut.clk', 3)
        sim.tick
        expect([bus(sim, :q, 0), bus(sim, :q, 1)]).to eq([0x42, 0x61])
        sim.poke('dut.clk', 0)
        sim.evaluate
        sim.poke('dut.clk', 3)
        sim.tick
        expect(bus(sim, :data_q)).to eq(0x77)
        expect(bus(sim, :q)).to eq(0x42)
      ensure
        sim.close if sim.respond_to?(:close)
      end

      it 'keeps independent write clocks and samples synchronous reads before writes' do
        sim = simulator(dual_clock, backend)
        sim.poke('dut.we', 3)
        sim.poke('dut.first', [0xA1, 0xA2])
        sim.poke('dut.second', [0xB1, 0xB2])
        sim.poke('dut.a', 1)
        sim.poke('dut.b', 2)
        sim.tick
        expect([bus(sim, :value), bus(sim, :value, 1)]).to eq([0xA1, 0xB2])
        sim.poke('dut.a', 2)
        sim.poke('dut.b', 1)
        sim.tick
        expect([bus(sim, :value), bus(sim, :value, 1)]).to eq([0xB1, 0xA2])
        expect([bus(sim, :sample), bus(sim, :sample, 1)]).to eq([0xA1, 0])
      ensure
        sim.close if sim.respond_to?(:close)
      end

      it 'preserves implicit ticks and applies asynchronous resets with a stopped clock' do
        sim = simulator(RHDL::HDL::DFlipFlop, backend)
        sim.poke('dut.en', 3)
        sim.poke('dut.d', 1)
        sim.tick
        expect(sim.peek('dut.q')).to eq(1)
        sim.poke('dut.d', 3)
        sim.tick
        expect(sim.peek('dut.q')).to eq(3)
        sim.poke('dut.clk', 0)
        sim.poke('dut.rst', 1)
        sim.evaluate
        expect(sim.peek('dut.q')).to eq(2)
        sim.poke('dut.rst', 0)
        sim.poke('dut.d', 0)
        sim.tick
        expect(sim.peek('dut.q')).to eq(2)
      ensure
        sim.close if sim.respond_to?(:close)
      end
    end
  end
end
