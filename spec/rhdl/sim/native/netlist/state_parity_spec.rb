# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../support/synth_memory'

RSpec.describe 'CIRCT netlist state and bus parity' do
  def sample(sim, name, lane)
    Array(sim.peek(name)).each_with_index.sum { |word, i| ((word >> lane) & 1) << i }
  end

  it 'keeps each packed word independent through the final active lane' do
    ir = RHDL::Codegen::Netlist::Lower.from_components([RHDL::HDL::NotGate.new('gate')])
    native = RHDL::Sim::Native::Netlist::Compiler.new(ir.to_json)
    lanes = native.lanes - 1
    sim = RHDL::Sim::Native::Netlist::Simulator.new(ir, backend: :compiler, lanes: lanes)
    bits = Array.new(lanes) { |i| (i % 9).zero? ? 1 : 0 }
    sim.poke('gate.a', bits)
    sim.evaluate
    expected = bits.each_with_index.sum { |bit, i| (bit ^ 1) << i }
    expect(sim.peek('gate.y')).to eq(expected)
    expect(sim.stats).to include(compiled: true, lanes: lanes)
    expect(sim.generated_code).to include('fn evaluate')
  ensure
    native&.close
    sim&.close
  end

  it 'rejects invalid net indices before generating an evaluator' do
    ir = { net_count: 1, gates: [{ type: :not, inputs: [1], output: 0 }],
           dffs: [], schedule: [0], inputs: {}, outputs: {} }
    expect { RHDL::Sim::Native::Netlist::Jit.new(ir.to_json) }.to raise_error(LoadError, /Invalid connections/)
  end

  %i[ruby interpreter jit compiler].each do |backend|
    context "with #{backend}" do
      let(:sim) do
        ir = RHDL::Codegen::Netlist::Lower.from_components([
          RHDL::SpecFixtures::InitializedRam.new('ram'),
          RHDL::HDL::SRLatch.new('latch')
        ])
        if backend == :ruby
          RHDL::Sim::Native::Netlist::RubySimulator.new(ir, lanes: 64)
        else
          RHDL::Sim::Native::Netlist::Simulator.new(ir, backend: backend, lanes: 64, simd: :scalar)
        end
      end

      it 'initializes complete buses and independently writes and resets parallel lanes' do
        sim.poke('ram.addr', [2, 11, 15])
        sim.evaluate
        read = -> { 3.times.map { |lane| sample(sim, 'ram.q', lane) } }
        expect(read.call).to eq([2045, 2036, 2032])
        sim.poke('ram.we', 0b101)
        sim.poke('ram.d', [0x341, 0x2bf, 0x742])
        sim.tick
        expect(read.call).to eq([0x341, 2036, 0x742])
        sim.reset
        sim.poke('ram.addr', [2, 11, 15])
        sim.evaluate
        expect(read.call).to eq([2045, 2036, 2032])
      end

      it 'settles enabled latches and their complements before a clock edge' do
        sim.reset
        sim.evaluate
        expect(sim.peek('latch.qn') & 7).to eq(7)
        sim.poke('latch.s', 7)
        sim.poke('latch.r', 4)
        sim.poke('latch.en', 5)
        sim.evaluate
        expect(sim.peek('latch.q') & 7).to eq(1)
        expect(sim.peek('latch.qn') & 7).to eq(6)
        sim.poke('latch.en', 2)
        sim.poke('latch.r', 1)
        sim.run_ticks(3)
        expect(sim.peek('latch.q') & 7).to eq(3)
        sim.reset
        sim.evaluate
        expect(sim.peek('latch.q') & 7).to eq(0)
      end
    end
  end
end
