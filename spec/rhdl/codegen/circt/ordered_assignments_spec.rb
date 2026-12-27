# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'

module RHDL::SpecFixtures
  class OrderedDecode < RHDL::Sim::Component
    input :a
    input :b
    input :c
    output :early, width: 4
    output :result, width: 4
    wire :flags, width: 4

    behavior do
      flags <= lit(0, width: 4)
      flags <= mux(a, lit(0x1a, width: 5), flags)
      early <= flags
      flags <= mux(b, ~flags, flags)
      flags <= mux(c, flags + lit(1, width: 4), flags)
      result <= flags
    end
  end
end

RSpec.describe 'CIRCT ordered combinational assignments' do
  let(:component) { RHDL::SpecFixtures::OrderedDecode }

  def vectors
    [0, 1].repeated_permutation(3).map do |a, b, c|
      before = a == 1 ? 10 : 0
      after = ((b == 1 ? ~before : before) + c) & 15
      [{ a: a, b: b, c: c }, [before, after]]
    end
  end

  it 'retains the Ruby behavior of each read, including intermediate widths' do
    dut = component.new('dut')
    vectors.each do |inputs, outputs|
      inputs.each { |pin, value| dut.set_input(pin, value) }
      dut.propagate
      expect(%i[early result].map { |pin| dut.get_output(pin) }).to eq(outputs)
    end
  end

  it 'produces a single driver per target before flattening or export' do
    targets = component.to_circt_nodes.assigns.map(&:target)
    expect(targets).to eq(targets.uniq)
  end

  it 'executes all priority paths through the gate netlist' do
    netlist = RHDL::Codegen::Netlist::Lower.from_components([component.new('dut')])
    sim = RHDL::Sim::Native::Netlist::RubySimulator.new(netlist, lanes: 1)
    vectors.each do |inputs, outputs|
      inputs.each { |pin, value| sim.poke("dut.#{pin}", value) }
      sim.evaluate
      expect(%w[early result].map do |pin|
        sim.peek("dut.#{pin}").each_with_index.sum { |value, bit| value[0] << bit }
      end).to eq(outputs)
    end
  end

  %i[interpreter jit compiler].each do |backend|
    it "runs matching MLIR and compact payloads with #{backend}" do
      [component.to_mlir, component.to_circt_design.runtime_json(compact_exprs: true)].each do |payload|
        sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
        vectors.each do |inputs, outputs|
          inputs.each { |pin, value| sim.poke(pin.to_s, value) }
          sim.evaluate
          expect(%w[early result].map { |pin| sim.peek(pin) }).to eq(outputs)
        end
      ensure
        sim&.close
      end
    end
  end

  it 'executes the same eight vectors in exported Verilog' do
    skip 'Icarus Verilog is required' unless HdlToolchain.iverilog_available?
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'dut.sv'), <<~SV)
        #{component.to_verilog(top_name: 'dut')}
        module tb;
          reg a,b,c;
          wire [3:0] early, result;
          dut d(.*);
          integer i;
          initial for(i=0;i<8;i=i+1) begin
            {a,b,c} = i;
            #1 $display("%d %d", early, result);
          end
        endmodule
      SV
      log, status = Open3.capture2e('iverilog', '-g2012', '-o', 'dut.vvp', 'dut.sv', chdir: dir)
      expect(status.success?).to be(true), log
      out, status = Open3.capture2e('vvp', 'dut.vvp', chdir: dir)
      expect(status.success?).to be(true), out
      expect(out.lines.map { |line| line.split.map { |n| Integer(n) } }).to eq(vectors.map(&:last))
    end
  end
end
