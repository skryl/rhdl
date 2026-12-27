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

  it 'requires explicit wired OR resolution and rejects delayed drivers' do
    source = <<~MLIR
      hw.module @bus(in %a: i4, in %b: i4, out result: i4) {
        %time = llhd.constant_time <0ns, 0d, 1e>
        %zero = hw.constant 0 : i4
        %shared = llhd.sig %zero : i4
        llhd.drv %shared, %a after %time : i4
        llhd.drv %shared, %b after %time : i4
        %y = llhd.prb %shared : i4
        hw.output %y : i4
      }
    MLIR
    expect { circt::Host.normalize_signals(source) }.to raise_error(ArgumentError, /multiple drivers/)
    expect do
      circt::Host.normalize_signals(source.sub('0ns', '1ns'), wired_or: ['bus.shared'])
    end.to raise_error(ArgumentError, /delayed driver/)
    design = circt::Design.from_mlir(circt::Host.normalize_signals(source, wired_or: ['bus.shared']))
    expect(design.mlir).not_to include('llhd.')
    RHDL::Sim::Session.open(design, backend: :interpreter) do |sim|
      sim.poke('a', 3)
      sim.poke('b', 10)
      sim.evaluate
      expect(sim.peek('result')).to eq(11)
    end
  end

  def javascript(bits = 8)
    compiler.register(:js) do |width, **|
      source, status = Open3.capture2e('node', 'examples/frontends/adder.mjs', width.to_s)
      raise source unless status.success?

      source
    end
    compiler.compile(bits, frontend: :js)
  end

  it 'combines an external emitter and independently registered backend and reopens it in standalone Ruby' do
    require_relative '../../../../examples/backends/truth_table'
    registry = RHDL::Sim::Backends.new
    registry.register(:table, TruthTable::Builder.new, capabilities: [:signals])
    expect(circt::Import).not_to receive(:from_mlir)
    expect(circt::Raise).not_to receive(:to_components)
    unit = javascript(3)
    Dir.mktmpdir do |root|
      model = registry.build(unit, backend: :table, cache: root)
      expect(model.backend).to eq(:table)
      RHDL::Sim::Session.open(model, registry: registry) do |sim|
        (0..7).each do |a|
          (0..7).each { |b| sim.poke(:a, a).poke(:b, b).evaluate.expect(:sum, a + b) }
        end
        expect { sim.trace }.to raise_error(RHDL::Sim::Unsupported)
      end

      script = <<~RUBY
        require_relative 'examples/backends/truth_table'
        registry = RHDL::Sim::Backends.new
        registry.register(:table, TruthTable::Builder.new, capabilities: [:signals])
        model = RHDL::Sim::Model.load(ARGV.fetch(0))
        RHDL::Sim::Session.open(model, registry: registry) do |sim|
          sim.poke(:a, 7).poke(:b, 6).evaluate.expect(:sum, 13)
        end
      RUBY
      env = { 'PATH' => '/nonexistent', 'RUBYOPT' => nil, 'RUBYLIB' => nil }
      output, status = Open3.capture2e(env, RbConfig.ruby, '--disable-gems', '-Ilib', '-e', script, File.dirname(model.path))
      expect(status).to be_success, output
      expect { registry.build(adder.to_circt_design, backend: :table, cache: root) }
        .to raise_error(RHDL::Sim::Unsupported, /input bits/)
    end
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
  it 'recompiles only generated Ruby in a clean process and binds the exact new MLIR to the model', timeout: 60 do
    source = <<~MLIR
      hw.module @Editable(in %a: i8, out y: i8) {
        %k = hw.constant 3 : i8
        %out = comb.xor %a, %k : i8
        hw.output %out : i8
      }
    MLIR
    raised = circt::Raise.to_sources(compiler.compile(source, frontend: :mlir), strict: true)
    expect(raised).to be_success
    ruby = raised.sources.fetch('Editable')
    Dir.mktmpdir do |dir|
      runner = <<~'RUBY'
        require 'rhdl'
        load ARGV.fetch(0)
        unit = Editable.to_circt_design(fresh: true)
        abort 'reused original source' unless unit.source_map.values == [:generated]
        RHDL::Sim::Session.open(unit, backend: :interpreter, cache: ARGV.fetch(1)) do |sim|
          digest = Digest::SHA256.hexdigest(unit.mlir)
          abort 'wrong lowering' unless sim.model.manifest.fetch('mlir_sha256') == digest
          puts "#{digest} #{sim.poke(:a, 1).evaluate.peek(:y)}"
        end
      RUBY
      samples = [ruby, ruby.gsub(/\b3\b/, '5')].map do |body|
        path = File.join(dir, 'editable.rb')
        File.write(path, body)
        log, status = Open3.capture2e(RbConfig.ruby, '-Ilib', '-e', runner, path, dir)
        expect(status).to be_success, log
        log.lines.last.split
      end
      expect(samples.map(&:last)).to eq(%w[2 4])
      expect(samples.first.first).not_to eq(samples.last.first)
    end
  end
end
