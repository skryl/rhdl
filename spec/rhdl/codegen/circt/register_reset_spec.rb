# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'

RSpec.describe 'CIRCT register reset timing' do
  def register_mlir(op)
    <<~MLIR
      hw.module @capture(in %clk: i1, in %rst: i1, in %data: i8, out q: i8) {
        %clock = seq.to_clock %clk
        %clear = hw.constant 3 : i8
        %state = #{op} %rst, %clear : i8
        hw.output %state : i8
      }
    MLIR
  end

  def raise_register(source)
    result = RHDL::Codegen.raise_circt_components(source, namespace: Module.new, top: 'capture', strict: true)
    expect(result.success?).to be(true), result.diagnostics.map(&:message).join("\n")
    result.components.fetch('capture')
  end

  def reset_edges(&block)
    [[0, 0], [1, 0], [0, 0], [0, 1], [1, 1]].map(&block).last(4)
  end

  def ruby_trace(component)
    chip = component.new('dut')
    chip.set_input(:data, 17)
    reset_edges do |clk, rst|
      chip.set_input(:rst, rst)
      chip.set_input(:clk, clk)
      chip.propagate
      chip.get_output(:q)
    end
  end

  def gate_trace(unit)
    sim = RHDL::Sim.gate_level(unit, lanes: 1)
    top = unit.top.name
    sim.poke("#{top}.data", [17])
    reset_edges do |clk, rst|
      sim.poke("#{top}.rst", rst)
      sim.poke("#{top}.clk", clk)
      clk == 1 ? sim.tick : sim.evaluate
      sim.peek("#{top}.q").each_with_index.sum { |bit, i| bit << i }
    end
  ensure
    sim&.close
  end

  def verilog_trace(design)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'dut.sv'), <<~SV)
        #{RHDL::Codegen.verilog(design)}
        module tb;
          reg clk = 0, rst = 0;
          reg [7:0] data = 17;
          wire [7:0] q;
          capture dut(.*);
          initial begin
            #1 clk = 1; #1 $display("%d", q);
            #1 clk = 0; #1 $display("%d", q);
            #1 rst = 1; #1 $display("%d", q);
            #1 clk = 1; #1 $display("%d", q);
          end
        endmodule
      SV
      log, status = Open3.capture2e('iverilog', '-g2012', '-s', 'tb', '-o', 'dut.vvp', 'dut.sv', chdir: dir)
      expect(status.success?).to be(true), log
      out, status = Open3.capture2e('vvp', 'dut.vvp', chdir: dir)
      expect(status.success?).to be(true), out
      out.lines.map { |line| Integer(line) }
    end
  end

  it 'preserves a computed synchronous clear and its runtime value' do
    source = <<~MLIR
      hw.module @capture(in %clk: i1, in %rst: i1, in %en: i1, in %data: i8, in %clear: i8, out q: i8) {
        %clock = seq.to_clock %clk
        %enabled = comb.and %en, %rst : i1
        %state = seq.compreg %data, %clock reset %enabled, %clear : i8
        hw.output %state : i8
      }
    MLIR
    fresh = raise_register(source).to_circt_design(fresh: true)
    [source, fresh.mlir, fresh.runtime_json].each do |payload|
      sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: :interpreter)
      sim.poke('data', 17)
      sim.poke('rst', 1)
      values = [[0, 9], [1, 23], [1, 11]].map do |en, clear|
        sim.poke('en', en)
        sim.poke('clear', clear)
        sim.poke('clk', 0)
        sim.evaluate
        sim.poke('clk', 1)
        sim.tick
        sim.peek('q')
      end
      expect(values).to eq([17, 23, 11])
    ensure
      sim&.close
    end
  end

  it 'materializes a computed asynchronous reset wire before raising' do
    source = <<~MLIR
      hw.module @capture(in %clk: i1, in %rst: i1, in %data: i8, out q: i8) {
        %clock = seq.to_clock %clk
        %lsb = comb.extract %data from 0 : (i8) -> i1
        %enabled = comb.and %lsb, %rst : i1
        %clear = hw.constant 3 : i8
        %state = seq.firreg %data clock %clock reset async %enabled, %clear : i8
        hw.output %state : i8
      }
    MLIR
    component = raise_register(source)
    fresh = component.to_circt_design(fresh: true)
    expect(fresh.mlir).to include('reset async')
    expect(ruby_trace(component)).to eq([17, 17, 3, 3])
  end

  it 'reports an unsupported variable asynchronous reset value instead of substituting zero' do
    source = register_mlir('seq.firreg %data clock %clock reset async').sub('%rst, %clear', '%rst, %data')
    result = RHDL::Codegen.import_circt_mlir(source, strict: true)
    expect(result.success?).to be(false)
    expect(result.diagnostics.map(&:message).join("\n")).to match(/asynchronous reset.*constant/)
  end

  it 'rejects an unknown reset timing at the DSL declaration' do
    component = Class.new(RHDL::Sim::SequentialComponent) { include RHDL::DSL::Sequential }
    expect do
      component.sequential(clock: :clk, reset: :rst, reset_kind: :later) { q <= data }
    end.to raise_error(ArgumentError, /reset_kind.*:sync/)
  end

  {
    'seq.compreg %data, %clock reset' => :sync,
    'seq.firreg %data clock %clock reset sync' => :sync,
    'seq.firreg %data clock %clock reset async' => :async
  }.each do |op, timing|
    context op do
      let(:source) { register_mlir(op) }
      let(:design) { RHDL::Codegen::CIRCT::Design.from_mlir(source) }
      let(:component) { raise_register(source) }
      let(:fresh) { component.to_circt_design(fresh: true) }
      let(:expected) { [17, 17, timing == :async ? 3 : 17, 3] }

      it 'keeps the original reset timing in Ruby and in the gate flip-flops' do
        expect(ruby_trace(component)).to eq(expected)
        [design, fresh].each do |unit|
          expect(gate_trace(unit)).to eq(expected)
        end
      end

      it 'preserves a reset asserted between edges in regenerated Verilog' do
        skip 'Icarus Verilog is required' unless HdlToolchain.iverilog_available?
        expect(verilog_trace(design)).to eq(expected)
        expect(verilog_trace(fresh)).to eq(expected)
      end

      it 'preserves reset timing in the MLIR and saved native inputs' do
        [source, design.runtime_json, fresh.mlir, fresh.runtime_json].each do |payload|
          %i[interpreter jit compiler].each do |backend|
            sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
            sim.poke('data', 17)
            values = reset_edges do |clk, rst|
              sim.poke('rst', rst)
              sim.poke('clk', clk)
              clk == 1 ? sim.tick : sim.evaluate
              sim.peek('q')
            end
            expect(values).to eq(expected)
          ensure
            sim&.close
          end
        end
      end
    end
  end
end
