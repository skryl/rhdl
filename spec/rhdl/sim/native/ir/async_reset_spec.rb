# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'

RSpec.describe 'Asynchronous reset in native CIRCT simulation' do
  def with_sim(payload, backend)
    sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
    yield sim
  ensure
    sim&.close
  end

  def reset_trace(sim, reset_name, asserted)
    # No rising edge occurs during the pulse. The register must keep
    # the reset value after release, even if the data input has changed.
    sim.poke('data', 17)
    [[0, false], [1, false], [0, false], [0, true], [0, false], [1, false]].map do |clock, reset|
      sim.poke(reset_name, reset ? asserted : 1 - asserted)
      sim.poke('clk', clock)
      clock == 1 ? sim.tick : sim.evaluate
      sim.peek('q')
    end
  end

  let(:source) do
    <<~MLIR
      hw.module @capture(in %clk: i1, in %rst: i1, in %data: i8, out q: i8) {
        %clock = seq.to_clock %clk
        %clear = hw.constant 3 : i8
        %state = seq.firreg %data clock %clock reset async %rst, %clear preset 0xA5 : i8
        hw.output %state : i8
      }
    MLIR
  end

  let(:wide_clear) { (1 << 256) | (1 << 153) | 101 }
  let(:hierarchy) do
    <<~MLIR
      hw.module @inner(in %clk: i1, in %rst_n: i1, in %data: i257, out q: i257) {
        %clock = seq.to_clock %clk
        %one = hw.constant true
        %reset = comb.xor %one, %rst_n : i1
        %clear = hw.constant #{wide_clear} : i257
        %state = seq.firreg %data clock %clock reset async %reset, %clear preset 0xA5 : i257
        hw.output %state : i257
      }
      hw.module @outer(in %clk: i1, in %rst_n: i1, in %data: i257, out q: i257) {
        %result = hw.instance "inst" @inner(clk: %clk: i1, rst_n: %rst_n: i1, data: %data: i257) -> (q: i257)
        hw.output %result : i257
      }
    MLIR
  end

  def payloads(mlir)
    design = RHDL::Codegen::CIRCT::Design.from_mlir(mlir)
    [mlir, design.runtime_json, design.runtime_json(compact_exprs: true)]
  end

  %i[interpreter jit compiler].each do |backend|
    it "handles a reset pulse entirely between edges in the #{backend}" do
      payloads(source).each do |payload|
        with_sim(payload, backend) do |sim|
          expect(reset_trace(sim, 'rst', 1)).to eq([165, 17, 17, 3, 3, 17])
        end
      end
    end

    it "retains all bits and active-low polarity through hierarchy flattening in the #{backend}" do
      payloads(hierarchy).each do |payload|
        with_sim(payload, backend) do |sim|
          expect(reset_trace(sim, 'rst_n', 0)).to eq([165, 17, 17, wide_clear, wide_clear, 17])
        end
      end
    end

    it "settles a reset triggered by another register before the next edge in the #{backend}" do
      chain = <<~MLIR
        hw.module @chain(in %clk: i1, in %rst: i1, out y: i8) {
          %clock = seq.to_clock %clk
          %one = hw.constant true
          %zero = hw.constant false
          %clear = hw.constant 42 : i8
          %state = seq.firreg %state clock %clock reset async %active, %clear preset 0xB : i8
          %active = seq.firreg %zero clock %clock reset async %rst, %one preset 0x0 : i1
          hw.output %state : i8
        }
      MLIR
      payloads(chain).each do |payload|
        with_sim(payload, backend) do |sim|
          sim.evaluate
          expect(sim.peek('y')).to eq(11)
          sim.poke('rst', 1)
          sim.tick
          expect(sim.peek('y')).to eq(42)
        end
      end
    end
  end
end
