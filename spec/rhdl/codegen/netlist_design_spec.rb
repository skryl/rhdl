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

  it 'executes CIRCT Synth on a copy and imports complemented edges by value identity' do
    design = RHDL::Codegen::CIRCT::Design.from_mlir(<<~MLIR)
      hw.module @adder(in %clk: !seq.clock, in %a: i4, in %b: i4, out sum: i4) {
        %d = comb.add %a, %b : i4
        %q = seq.compreg %d, %clk : i4
        hw.output %q : i4
      }
    MLIR
    original = design.bytecode.dup
    expect(RHDL::Codegen::Netlist::Synthesis).to receive(:lower).with(design).and_call_original
    expect_any_instance_of(RHDL::Codegen::CIRCT::Design).not_to receive(:flat)
    ir = RHDL::Codegen::Netlist::Lower.from_components(design)
    expect(design.bytecode).to eq(original)
    expect(design.operations.map(&:name)).to include('comb.add')
    expect(ir.gates.map(&:type).uniq - %i[not and buf const]).to be_empty
    expect(ir.gates.map(&:type)).to include(:and, :not)
    expect(ir.dffs.size).to eq(4)
    saved = RHDL::Codegen::Netlist::IR.from_json(ir.to_json)
    sim = RHDL::Sim::Native::Netlist::RubySimulator.new(saved, lanes: 1)
    (0..15).to_a.product((0..15).to_a).each do |a, b|
      sim.poke('adder.a', [a])
      sim.poke('adder.b', [b])
      sim.tick
      expect(Array(sim.peek('adder.sum')).each_with_index.sum { |bit, i| (bit & 1) << i }).to eq((a + b) & 15)
    end
  end

  it 'keeps an instance pin independent of a same-spelled top input after synthesis' do
    design = RHDL::Codegen::CIRCT::Design.from_mlir(<<~MLIR)
      hw.module @Pass(in %a : i8, out y : i8) {
        hw.output %a : i8
      }
      hw.module @dut(in %u__y : i8, in %d : i8, out result : i8) {
        %child = hw.instance "u" @Pass(a: %d : i8) -> (y: i8)
        %v = comb.xor %u__y, %child : i8
        hw.output %v : i8
      }
    MLIR
    ir = RHDL::Codegen::Netlist::Lower.from_components(design)
    sim = RHDL::Sim::Native::Netlist::RubySimulator.new(ir, lanes: 1)
    sim.poke('dut.u__y', [5])
    sim.poke('dut.d', [3])
    sim.evaluate
    expect(value(sim, :result)).to eq(6)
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
