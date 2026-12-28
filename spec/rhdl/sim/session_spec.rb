# frozen_string_literal: true

require 'spec_helper'
require_relative '../../fixtures/circt/accumulator'

RSpec.describe 'Backend-neutral simulation sessions' do
  let(:design) { ConformanceAccumulator.to_circt_design(fresh: true) }
  let(:session) { RHDL::Sim::Session }
  let(:ruby_trace) do
    env = { 'PATH' => '/nonexistent', 'RHDL_MINIMAL_RUNTIME' => '1', 'RUBYOPT' => nil, 'RUBYLIB' => nil }
    output, status = Open3.capture2e(env, RbConfig.ruby, '--disable-gems', '-Ilib', 'spec/fixtures/circt/accumulator.rb')
    expect(status).to be_success, output
    output.strip.split(',').map { |x| Integer(x) }
  end

  it 'checks the dependency-free interpreter between and at every clock edge' do
    expect(ruby_trace.length).to eq(514)
    expect(ruby_trace.first(8)).to eq([0, 0, 0, 250, 250, 4, 4, 4])
  end

  %i[interpreter jit compiler arcilator verilator].each do |backend|
    it "agrees with the reference and independent oracle on #{backend}", timeout: 90 do
      session.open(design, backend: backend) do |sim|
        trace = AccumulatorVectors.check(backend) do |pins|
          pins.each { |key, value| sim.poke(key, value) }
          pins[:clk].zero? ? sim.evaluate : sim.commit
          sim.peek(:q)
        end
        expect(trace).to eq(ruby_trace)
        expect { sim.poke(:q, 1) }.to raise_error(ArgumentError, /Cannot drive q/)
        expect(sim.peek(:q)).to eq(trace.last)
      end
    end
  end

  %i[interpreter jit compiler].each do |backend|
    it "records settled samples and stops tracing after a failing block on #{backend}" do
      session.open(design, backend: backend) do |sim|
        expect { sim.trace { raise 'test failure' } }.to raise_error('test failure')
        vcd = sim.trace do |traced|
          traced.poke(:d, 42).poke(:en, 1).step(:clk).expect(:q, 42)
        end
        expect(vcd).to include('$enddefinitions', ' q ', 'b00101010 ')
        expect(vcd.scan(/^#\d+$/).size).to be >= 2
        expect { sim.finish_trace }.to raise_error(IOError, /not tracing/)
        sim.trace
        sim.step(:clk).expect(:q, 84)
        expect(sim.finish_trace).to include('b01010100 ')
      end
    end
  end

  it 'rejects a plugin returning a saved model for the wrong backend or design' do
    registry = RHDL::Sim::Backends.new
    wrong = RHDL::Sim::Backends.default.build(design, backend: :interpreter)
    builder = double('builder', build: wrong, open: nil)
    registry.register(:custom, builder, capabilities: [:signals])
    registry.register(:interpreter, builder, capabilities: [:signals])
    expect(builder).not_to receive(:open)
    expect { session.open(design, backend: :custom, registry: registry) }.to raise_error(ArgumentError, /backend/)
    other = RHDL::Codegen::CIRCT::Design.from_mlir("hw.module @other() { hw.output }\n")
    expect { session.open(other, backend: :interpreter, registry: registry) }.to raise_error(ArgumentError, /design/)
  end

  it 'keeps independent sessions and reports the first failing signal with cycle and clock' do
    a = session.open(design, backend: :interpreter)
    b = session.open(design, backend: :interpreter)
    a.reset(:rst, clock: :clk)
    a.poke(:d, 13).poke(:en, 1).step(:clk)
    a.expect(:q, 13)
    expect { a.expect(:q, 14) }.to raise_error(/interpreter.*cycle=.*clk.*q.*14.*13/)
    a.close
    b.expect(:q, 0)
    expect { b.poke(:missing, 1) }.to raise_error(ArgumentError, /missing/)
    expect { b.checkpoint }.to raise_error(RHDL::Sim::Unsupported, /checkpoint/)
  ensure
    a&.close
    b&.close
  end

  it 'registers an independent backend and closes it even when an assertion fails' do
    registry = RHDL::Sim::Backends.new
    implementation = Object.new
    runtime = double('runtime', close: true)
    implementation.define_singleton_method(:build) { |unit, **| unit.top_name }
    implementation.define_singleton_method(:open) { |_model| runtime }
    registry.register(:test, implementation, capabilities: %i[signals])
    expect(runtime).to receive(:close).once
    expect do
      session.open(design, backend: :test, registry: registry) { |sim| sim.trace }
    end.to raise_error(RHDL::Sim::Unsupported, /trace/)
    expect { session.open(design, backend: :missing, registry: registry) }.to raise_error(ArgumentError, /missing/)
  end

  it 'rejects swapped files and mismatched identity when reopening a cached model' do
    Dir.mktmpdir do |root|
      registry = RHDL::Sim::Backends.default
      model = registry.build(design, backend: :interpreter, cache: root)
      dir = File.dirname(model.path)
      expect { RHDL::Sim::Model.load(dir, model_id: 'stale') }.to raise_error(ArgumentError, /identity/)
      expect { RHDL::Sim::Model.load(dir, backend: :jit) }.to raise_error(ArgumentError, /backend/)
      session.open(RHDL::Sim::Model.load(dir)) { |sim| sim.expect(:q, 0) }
      File.binwrite(model.path, 'other')
      expect { session.open(model) }.to raise_error(ArgumentError, /digest/)
      expect { registry.build(design, backend: :interpreter, cache: root) }.to raise_error(ArgumentError, /digest/)
    end
  end

  it 'keeps the model capabilities and source map available without compiler tools' do
    Dir.mktmpdir do |root|
      model = RHDL::Sim::Backends.default.build(design, backend: :interpreter, cache: root, debug: true)
      dir = File.dirname(model.path)
      original = ENV['PATH']
      begin
        ENV['PATH'] = ''
        saved = RHDL::Sim::Model.load(dir)
        expect(saved.manifest.fetch('circt')).to eq(RHDL::Codegen::CIRCT::Verifier::RELEASE)
        expect(saved.manifest.fetch('capabilities')).to include('signals', 'internal_probes')
        expect(saved.origins(:q).map { |location| location.fetch('file') }).to include('spec/fixtures/circt/accumulator.rb')
        session.open(saved) do |sim|
          expect { sim.expect(:q, 2) }.to raise_error(/interpreter.*accumulator.rb:\d+/)
        end
      ensure
        ENV['PATH'] = original
      end
      File.binwrite(File.join(dir, 'sources.json'), '{}')
      expect { RHDL::Sim::Model.load(dir) }.to raise_error(ArgumentError, /[Ss]ource map digest/)
    end
  end

  it 'invalidates a cached Rust plan when a host lowering header changes' do
    builder = RHDL::Sim::Backends.default.fetch(:interpreter).builder
    host = RHDL::Codegen::CIRCT::Host
    Dir.mktmpdir do |root|
      file = File.join(root, 'lowering.h')
      File.write(file, 'before')
      stub_const('RHDL::Codegen::CIRCT::Host::SOURCES', host::SOURCES + [file])
      first = builder.lowering_digest
      expect(builder.lowering_digest).to equal(first)
      stamp = File.mtime(file)
      staged = File.join(root, 'replacement.h')
      File.write(staged, 'second')
      File.utime(stamp, stamp, staged)
      File.rename(staged, file)
      second = builder.lowering_digest
      expect(second).not_to eq(first)
      File.write(file, 'edited in place')
      expect(builder.lowering_digest).not_to eq(second)
    end
  end

  it 'rejects changes to a saved model manifest before opening its binary' do
    Dir.mktmpdir do |root|
      model = RHDL::Sim::Backends.default.build(design, backend: :interpreter, cache: root)
      dir = File.dirname(model.path)
      manifest = File.join(dir, 'manifest.json')
      info = JSON.parse(File.read(manifest))
      info['ports'][0]['width'] += 1
      File.write(manifest, JSON.generate(info))
      expect { RHDL::Sim::Model.load(dir) }.to raise_error(ArgumentError, /[Mm]anifest digest/)
    end
  end
end
