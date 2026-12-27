# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'

RSpec.describe 'CIRCT frontend contract' do
  let(:circt) { RHDL::Codegen::CIRCT }
  let(:compiler) { circt::Compiler.new }
  let(:adder) do
    klass = Class.new(RHDL::Sim::Component) do
      include RHDL::DSL::Behavior
      input :a, width: 8
      input :b, width: 8
      output :sum, width: 9
      behavior { sum <= a + b }
    end
    stub_const('BoundaryAdder', klass)
  end

  def javascript
    compiler.register(:js) do |width, **|
      source, status = Open3.capture2e('node', 'examples/frontends/adder.mjs', width.to_s)
      raise source unless status.success?

      source
    end
    compiler.compile(8, frontend: :js)
  end

  it 'accepts externally emitted bytecode without reimporting source' do
    original = javascript
    copy = compiler.compile(original.bytecode, frontend: :mlir)
    expect(copy.interface).to eq(original.interface)
    expect(copy.operations.map(&:location).join).to include('adder.mjs')
    expect { compiler.compile('x', frontend: :absent) }.to raise_error(ArgumentError, /absent/)
  end

  %i[interpreter verilator].each do |backend|
    it "checks the ninth carry bit from Ruby, JS and SystemVerilog on #{backend}", timeout: 120 do
      expect(circt::Import).not_to receive(:from_mlir)
      expect(circt::Raise).not_to receive(:to_components)
      rtl = compiler.compile('spec/fixtures/circt/adder.sv', frontend: :systemverilog, top: 'adder')
      expect(rtl.operations.map(&:location).join).to include('adder.sv')
      [compiler.compile(adder, frontend: :ruby, top: 'adder'), javascript, rtl].each do |unit|
        RHDL::Sim::Session.open(unit, backend: backend) do |sim|
          [[0, 0, 0], [200, 101, 301], [255, 255, 510]].each do |a, b, sum|
            sim.poke(:a, a).poke(:b, b).evaluate.expect(:sum, sum)
          end
        end
      end
    end
  end

  it 'inspects external declarations and rejects unbound execution' do
    design = compiler.compile(<<~MLIR, frontend: :mlir)
      hw.module.extern @BlackBox(in %x: i1, out z: i1)
      hw.module @Top(in %a: i1, out y: i1) {
        %r = hw.instance "box" @BlackBox(x: %a: i1) -> (z: i1)
        hw.output %r : i1
      }
    MLIR
    expect(design.hierarchy.fetch('BlackBox')).to be_external
    expect { RHDL::Sim::Session.open(design, backend: :interpreter) }.to raise_error(ArgumentError, /Unbound.*BlackBox/)
  end

  it 'preserves the unit for export if a typed Ruby projection is unsupported' do
    unit = compiler.compile(<<~MLIR, frontend: :mlir)
      hw.module @Shift(in %d: i8, out q: i8) {
        %r = comb.reverse %d : i8 loc("reverse.sv":4:8)
        hw.output %r : i8
      }
    MLIR
    namespace = Module.new
    result = circt::Raise.to_components(unit, namespace: namespace, strict: true)
    expect(result).not_to be_success
    expect(result.diagnostics.map(&:message).join).to include('comb.reverse', 'reverse.sv')
    expect(namespace.constants(false)).to be_empty
    expect(unit.operations.map(&:name)).to include('comb.reverse')
    expect(RHDL::Codegen.verilog_from_mlir(unit.mlir)).to include('module Shift')
  end
end
