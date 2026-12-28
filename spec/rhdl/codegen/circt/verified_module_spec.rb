# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'

RSpec.describe 'Verified CIRCT module boundary' do
  let(:circt) { RHDL::Codegen::CIRCT }
  let(:register) do
    <<~MLIR
      hw.module @Reg8(in %clock : !seq.clock, in %d : i8, out q : i8) {
        %r = seq.compreg %d, %clock : i8 loc("counter.sv":7:3)
        hw.output %r : i8
      }
    MLIR
  end

  it 'loads conversion passes only for import operations that need them', timeout: 60 do
    host = circt::Host
    reader = host.executable('inspect')
    importer = host.executable('materialize-initializers')
    expect(importer).not_to eq(reader)
    expect(host.executable('lower-scf')).to eq(importer)
    expect(host.executable('attach-presets')).to eq(reader)
    expect(host.executable).to eq(reader)
  end

  it 'keeps typed clocks and operation origins across text and bytecode without raising Ruby' do
    expect(circt::Import).not_to receive(:from_mlir)
    design = circt::Design.from_mlir(register)
    expect(design.bytecode).to be_frozen
    expect(design.bytecode).to start_with("ML\xefR".b)
    [design, circt::Design.from_mlir(design.bytecode)].each do |unit|
      expect(unit.top.name).to eq('Reg8')
      expect(unit.top.ports.map { |p| [p.name.to_s, p.width] }).to eq([['clock', 1], ['d', 8], ['q', 8]])
      expect(unit.interface.map(&:type)).to eq(%w[!seq.clock i8 i8])
      reg = unit.operations.find { |op| op.name == 'seq.compreg' }
      expect(reg.location).to include('"counter.sv":7:3')
      expect(unit.operations).to be_frozen
      expect(unit.bytecode).to eq(design.bytecode)
    end
  end

  it 'derives every public module and flat view from the verified unit' do
    unit = RHDL::HDL::Register.to_circt_design(parameters: { width: 12 }, fresh: true)
    expect(unit.modules.equal?(unit.typed_modules)).to be(true)
    expect(unit.top.equal?(unit.typed_modules.last)).to be(true)
    expect(circt::Flatten).not_to receive(:to_flat_module)
    expect(unit.flat.ports.map(&:width)).to eq(unit.interface.map(&:width))
    projection = ->(design) { design.modules.map { |mod| circt::ModuleView.serialize_module(mod, expr_cache: {}) } }
    expect(projection.call(unit)).to eq(projection.call(circt::Design.from_mlir(unit.bytecode)))
  end

  it 'builds a raising report from the verified design without parsing assembly in Ruby' do
    expect(circt::Import).not_to receive(:from_mlir)
    text = register.sub('!seq.clock', 'i1').sub('%r =', "%clk = seq.to_clock %clock\n  %r =").sub('%d, %clock', '%d, %clk')
    result, unit = circt::Design.import_mlir(text)
    expect(result).to be_success
    expect(result.op_census).to include('hw.module' => 1, 'seq.compreg' => 1)
    expect(result.module_spans.fetch('Reg8')).to eq(start_line: 1, end_line: 5)
    expect(result.modules.first).to equal(unit.top)
    expect(circt::Raise.to_sources(result, strict: true)).to be_success
  end

  it 'keeps an explicit conversion on a one-bit physical clock' do
    mlir = register.sub('!seq.clock', 'i1').sub('%r =', "%clk = seq.to_clock %clock\n  %r =").sub('%d, %clock', '%d, %clk')
    unit = circt::Design.from_mlir(mlir)
    expect(unit.interface.first.type).to eq('i1')
    expect(unit.operations.map(&:name)).to include('seq.to_clock', 'seq.compreg')
  end

  it 'resolves roots once and binds model identities to the selected hierarchy' do
    mlir = register + register.gsub('Reg8', 'Other')
    expect { circt::Design.from_mlir(mlir) }.to raise_error(ArgumentError, /top.*Other.*Reg8/i)
    expect { circt::Design.from_mlir(mlir, top: 'Missing') }.to raise_error(ArgumentError, /Missing/)
    a, b, again = %w[Reg8 Other Reg8].map { |name| circt::Design.from_mlir(mlir, top: name) }
    expect(a.fingerprint).to eq(b.fingerprint)
    expect(a.model_key(:interpreter)).not_to eq(b.model_key(:interpreter))
    expect(a.model_key(:interpreter)).to eq(again.model_key(:interpreter))
    expect(a.model_key(:interpreter)).not_to eq(a.model_key(:jit))
    expect(a.bytecode).to eq(b.bytecode)
    expect(a.mlir).to eq(mlir)
  end

  it 'rejects a plugin that supplies a cached design with the wrong top' do
    compiler = circt::Compiler.new
    cached = circt::Design.from_mlir(register + register.gsub('Reg8', 'Other'), top: 'Reg8')
    compiler.register(:cached) { |_input, top:| cached }
    expect(compiler.compile(nil, frontend: :cached, top: :Reg8)).to equal(cached)
    expect { compiler.compile(nil, frontend: :cached, top: :Other) }
      .to raise_error(circt::FrontendError, /cached.*Reg8.*Other/)
  end

  it 'projects a selected child from a clone, retaining aliases and the original hierarchy' do
    source = <<~MLIR
      #origin = loc("pins.sv":12:4)
      module attributes {test.unit = "pair"} {
        hw.module @Child(in %a : i8, out z : i8) {
          %mask = hw.constant 10 : i8 loc(#origin)
          %v = comb.xor %a, %mask : i8
          hw.output %v : i8
        }
        hw.module @Parent(in %a : i8, out z : i8) {
          %out = hw.instance "inner" @Child(a: %a: i8) -> (z: i8)
          hw.output %out : i8
        }
      }
    MLIR
    child = circt::Design.from_mlir(source, top: 'Child')
    parent = circt::Design.from_mlir(child.bytecode)
    expect(parent.hierarchy.keys).to eq(%w[Child Parent])
    expect(child.runtime_mlir).to include('@Child', 'pins.sv', 'test.unit')
    expect(child.runtime_mlir).not_to include('@Parent')
    expect(child.mlir).to eq(source)
    expect(parent.mlir).to include('@Parent')
    expect(child.bytecode).to eq(parent.bytecode)
    expect(circt::Design.from_mlir(child.runtime_mlir).top_name).to eq('Child')
  end
end
