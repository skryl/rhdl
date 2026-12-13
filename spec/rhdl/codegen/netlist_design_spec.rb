# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'
require_relative '../../support/synth_memory'

module RHDL::SpecFixtures
  class ModifiedAndGate < RHDL::HDL::AndGate
    behavior { y <= a0 ^ a1 }
  end

  class ReadOnlyChild < RHDL::Sim::Component
    input :addr, width: 4
    output :q, width: 11
    instance :child, InitializedRam
    port :addr => [:child, :addr]
    port [:child, :q] => :q
  end

  class SynthOps < RHDL::Sim::Component
    parameter :bits, default: 4
    input :a, width: :bits
    input :b, width: :bits
    output :left, width: :bits
    output :right, width: :bits
    output :arithmetic, width: :bits
    output :product, width: :bits
    output :quotient, width: :bits
    output :rest, width: :bits
    output :signed_quotient, width: :bits
    output :signed_rest, width: :bits
    behavior do
      left <= a << b
      right <= a >> b
      arithmetic <= a.shrs(b)
      product <= a * b
      quotient <= a / b
      rest <= a % b
      signed_quotient <= a.divs(b)
      signed_rest <= a.mods(b)
    end
  end

end

RSpec.describe 'Verified CIRCT netlist lowering' do
  def simulator(component)
    RHDL::Sim.gate_level([component], lanes: 1)
  end

  def value(sim, signal)
    Array(sim.peek("dut.#{signal}")).each_with_index.sum { |bit, i| (bit & 1) << i }
  end

  it 'uses actual operations even for subclasses of a built-in gate' do
    sim = simulator(RHDL::SpecFixtures::ModifiedAndGate.new('dut'))
    sim.poke('dut.a0', 1)
    sim.poke('dut.a1', 1)
    sim.evaluate
    expect(value(sim, :y)).to eq(0)
  end

  it 'lowers typed operations without serializing an intermediate runtime payload' do
    expect(RHDL::Codegen::CIRCT::RuntimeJSON).not_to receive(:dump)
    sim = simulator(RHDL::SpecFixtures::SynthOps.new('dut', bits: 8))
    [[129, 2], [7, 3], [255, 255], [128, 255], [13, 8], [127, 250], [0, 0]].each do |a, b|
      sim.poke('dut.a', [a])
      sim.poke('dut.b', [b])
      sim.evaluate
      sa, sb = [a, b].map { |v| v >= 128 ? v - 256 : v }
      q = sb.zero? ? 0 : (sa.abs / sb.abs) * (sa * sb < 0 ? -1 : 1)
      expect(%i[left right arithmetic product quotient rest signed_quotient signed_rest].map { |s| value(sim, s) })
        .to eq([a << b, a >> b, sa >> b, a * b, b.zero? ? 0 : a / b, b.zero? ? 0 : a % b,
                q, sb.zero? ? 0 : sa - q * sb].map { |v| v & 255 })
    end
  end

  it 'preserves a child memory image without storage gates when writes are tied off' do
    dut = RHDL::SpecFixtures::ReadOnlyChild.new('dut')
    ir = RHDL::Codegen::Netlist::Lower.from_components([dut])
    expect(ir.dffs.size).to eq(0)
    sim = simulator(dut)
    16.times do |addr|
      sim.poke('dut.addr', [addr])
      sim.tick
      expect(value(sim, :q)).to eq(0x7ff - addr)
    end
  end

  it 'samples the prior memory value on a synchronous read during a write' do
    sim = simulator(RHDL::SpecFixtures::SynthMemory.new('dut'))
    sim.poke('dut.addr', [2])
    sim.poke('dut.d', [0xa5])
    sim.poke('dut.we', 1)
    sim.tick
    expect(value(sim, :q)).to eq(0xa5)
    expect(value(sim, :sample)).to eq(0)
    sim.poke('dut.we', 0)
    sim.tick
    expect(value(sim, :sample)).to eq(0xa5)
    sim.poke('dut.addr', [1])
    sim.evaluate
    expect(value(sim, :q)).to eq(0)
  end
end
