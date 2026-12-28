# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'
require 'tmpdir'

RSpec.describe 'Native binary plans' do
  let(:circt) { RHDL::Codegen::CIRCT }
  let(:native) { RHDL::Sim::Native::IR }
  let(:source) do
    <<~MLIR
      hw.module @Reg8(in %clock : !seq.clock, in %d : i8, out q : i8) {
        %r = seq.compreg %d, %clock : i8 loc("counter.sv":7:3)
        hw.output %r : i8
      }
    MLIR
  end
  let(:ruby_register) do
    klass = Class.new(RHDL::Sim::SequentialComponent) do
      include RHDL::DSL::Behavior
      include RHDL::DSL::Sequential
      input :clock
      input :d, width: 8
      output :q, width: 8
      sequential(clock: :clock) { q <= d }
    end
    stub_const('PlanRegister', klass)
    klass.to_circt_design(fresh: true)
  end

  def check_edges(sim)
    q = 0
    [0, 250, 4, 255].each do |d|
      sim.poke('clock', 0)
      sim.poke('d', d)
      sim.evaluate
      expect(sim.peek('q')).to eq(q)
      sim.poke('clock', 1)
      sim.tick
      expect(sim.peek('q')).to eq(d)
      q = d
    end
  ensure
    sim&.close
  end

  it 'runs independently emitted and Ruby registers without a text reader, flattener or JSON' do
    expect(circt::Import).not_to receive(:from_mlir)
    expect(circt::Flatten).not_to receive(:to_flat_module)
    expect(circt::RuntimeJSON).not_to receive(:dump)
    expect_any_instance_of(circt::Design).not_to receive(:flat)
    [circt::Design.from_mlir(source), ruby_register].each do |unit|
      plan = native::Plan.compile(unit, backend: :interpreter)
      expect(plan.bytes).to start_with("RHDP".b)
      expect(plan.model_id).to eq(unit.model_key(:interpreter))
      check_edges(native::Simulator.new(plan))
      check_edges(native::Simulator.new(unit))
    end
    check_edges(native::Simulator.new(source, input_format: :mlir))
  end

  it 'reopens the exact bytes without loading the compiler in a separate process' do
    Dir.mktmpdir do |dir|
      plan = native::Plan.compile(circt::Design.from_mlir(source), backend: :interpreter)
      path = File.join(dir, 'register.rhdp')
      File.binwrite(path, plan.bytes)
      script = <<~'RUBY'
        require 'rhdl/sim/native/ir/simulator'
        native = RHDL::Sim::Native::IR
        sim = native::Simulator.new(native::Plan.load(File.binread(ARGV[0]), model_id: ARGV[1]))
        begin
          sim.poke('clock', 0)
          sim.poke('d', 250)
          sim.evaluate
          sim.poke('clock', 1)
          sim.tick
          abort 'wrong register value' unless sim.peek('q') == 250
          abort 'compiler loaded' if defined?(RHDL::Codegen::CIRCT::Host)
        ensure
          sim.close
        end
      RUBY
      env = { 'PATH' => '/nonexistent', 'RUBYOPT' => nil, 'RUBYLIB' => nil, 'LD_LIBRARY_PATH' => nil }
      log, status = Open3.capture2e(env, RbConfig.ruby, '--disable-gems', '-Ilib', '-e', script, path, plan.model_id)
      expect(status).to be_success, log
    end
  end

  it 'exposes internal register storage immediately after reset, before combinational evaluation' do
    text = <<~MLIR
      hw.module @Cpu(in %clk : !seq.clock, in %reset : i1, in %d : i16, out q : i16) {
        %vector = hw.constant 65532 : i16
        %addr_q = seq.firreg %d clock %clk reset async %reset, %vector : i16 loc("rhdl.addr"("cpu.rb":12:3))
        hw.output %addr_q : i16
      }
    MLIR
    design = circt::Design.from_mlir(text)
    sim = native::Simulator.new(circt::Design.from_mlir(design.bytecode))
    sim.reset
    expect(sim.peek('addr')).to eq(0xfffc)
    sim.evaluate
    expect(sim.peek('q')).to eq(0xfffc)
  ensure
    sim&.close
  end

  it 'keeps top ports distinct from a child with the same flattened pin names' do
    text = <<~MLIR
      hw.module @Pass(in %a : i8, out y : i8) {
        hw.output %a : i8
      }
      hw.module @Top(in %u__a : i8, in %u__y : i8, in %d : i8, out result : i8) {
        %child = hw.instance "u" @Pass(a: %d : i8) -> (y: i8)
        %v = comb.xor %u__y, %child : i8
        hw.output %v : i8
      }
    MLIR
    sim = native::Simulator.new(circt::Design.from_mlir(text))
    sim.poke('u__a', 7)
    sim.poke('u__y', 5)
    sim.poke('d', 3)
    sim.evaluate
    expect(%w[u__a u__y result].map { |name| sim.peek(name) }).to eq([7, 5, 6])
  ensure
    sim&.close
  end

  it 'keeps separate register state for nested and sibling instances with identical flattened paths' do
    text = <<~MLIR
      hw.module @Cell(in %clk : !seq.clock, in %d : i8, out pc : i8) {
        %pc_q = seq.firreg %d clock %clk : i8
        hw.output %pc_q : i8
      }
      hw.module @Layer(in %clk : !seq.clock, in %d : i8, out y : i8) {
        %q = hw.instance "v" @Cell(clk: %clk : !seq.clock, d: %d : i8) -> (pc: i8)
        hw.output %q : i8
      }
      hw.module @Top(in %clk : !seq.clock, in %a : i8, in %b : i8, out left : i8, out right : i8) {
        %l = hw.instance "u" @Layer(clk: %clk : !seq.clock, d: %a : i8) -> (y: i8)
        %r = hw.instance "u__v" @Cell(clk: %clk : !seq.clock, d: %b : i8) -> (pc: i8)
        hw.output %l, %r : i8, i8
      }
    MLIR
    design = circt::Design.from_mlir(text)
    sim = native::Simulator.new(circt::Design.from_mlir(design.bytecode))
    [[0x52, 0xa4], [0xff, 0]].each do |a, b|
      sim.poke('clk', 0)
      sim.poke('a', a)
      sim.poke('b', b)
      sim.evaluate
      sim.poke('clk', 1)
      sim.tick
      expect([sim.peek('left'), sim.peek('right')]).to eq([a, b])
    end
  ensure
    sim&.close
  end

  it 'keeps the storage writable when one register drives two named child outputs' do
    text = <<~MLIR
      hw.module @Storage(in %clk : !seq.clock, in %d : i8, out pc : i8, out pc_q : i8) {
        %pc_q = seq.firreg %d clock %clk : i8
        hw.output %pc_q, %pc_q : i8, i8
      }
      hw.module @Top(in %clk : !seq.clock, in %d : i8, out left : i8, out right : i8) {
        %a, %b = hw.instance "child" @Storage(clk: %clk: !seq.clock, d: %d: i8) -> (pc: i8, pc_q: i8)
        hw.output %a, %b : i8, i8
      }
    MLIR
    sim = native::Simulator.new(circt::Design.from_mlir(text))
    sim.poke('child__pc', 0xa5)
    sim.evaluate
    expect(%w[child__pc child__pc_q left right].map { |pin| sim.peek(pin) }).to eq([0xa5] * 4)
    sim.poke('d', 22)
    sim.poke('clk', 1)
    sim.tick
    expect(%w[child__pc child__pc_q left right].map { |pin| sim.peek(pin) }).to eq([22] * 4)
  ensure
    sim&.close
  end

  it 'rejects stale identities, sizes, payloads and versions before creating a simulator' do
    bytes = native::Plan.compile(ruby_register, backend: :interpreter).bytes
    [bytes[0...-1], bytes + 'x', bytes.dup.tap { |b| b.setbyte(4, 99) },
     bytes.dup.tap { |b| b.setbyte(-1, b.getbyte(-1) ^ 1) }].each do |invalid|
      expect { native::Plan.load(invalid) }.to raise_error(ArgumentError)
    end
    expect { native::Plan.load(bytes, model_id: '0' * 64) }.to raise_error(ArgumentError, /model/i)
  end

  it 'rejects ambiguous raw MLIR before entering Rust' do
    expect { native::Simulator.new(source + source.gsub('Reg8', 'Second'), input_format: :mlir) }
      .to raise_error(ArgumentError, /top.*Reg8.*Second/)
  end
  it 'samples a shared inverted clock only on the falling edge before and after raising' do
    text = <<~MLIR
      hw.module @NegativeEdge(in %clk: i1, in %d: i8, out q: i8, out delayed: i8) {
        %clock = seq.to_clock %clk
        %fall = seq.clock_inv %clock
        %a = seq.compreg %d, %fall : i8
        %b = seq.compreg %a, %fall : i8
        hw.output %a, %b : i8, i8
      }
    MLIR
    unit = circt::Design.from_mlir(text)
    raised = circt::Raise.to_components(unit, strict: true)
    expect(raised).to be_success
    [unit, raised.components.fetch('NegativeEdge').to_circt_design(fresh: true)].each do |design|
      RHDL::Sim::Session.open(design, backend: :interpreter) do |sim|
        sim.poke(:clk, 1).poke(:d, 9).evaluate.commit
        sim.expect(:q, 0)
        sim.poke(:clk, 0).commit.expect(:q, 9).expect(:delayed, 0)
        sim.poke(:clk, 1).poke(:d, 21).commit.expect(:q, 9)
        sim.poke(:clk, 0).commit.expect(:q, 21).expect(:delayed, 9)
      end
    end
  end

  it 'stores equivalent computations once while retaining both probe paths' do
    source = <<~MLIR
      hw.module @pair(in %x: i8, out a: i8, out b: i8) {
        %left = comb.add %x, %x : i8
        %right = comb.add %x, %x : i8
        %a = hw.wire %left name "probe_a" : i8
        %b = hw.wire %right name "probe_b" : i8
        hw.output %a, %b : i8, i8
      }
    MLIR
    shared = source.sub(/ *%right = .*\n/, '').sub('wire %right', 'wire %left')
    a, b = [source, shared].map do |text|
      plan = native::Plan.compile(circt::Design.from_mlir(text), backend: :interpreter)
      sim = native::Simulator.new(plan, backend: :interpreter)
      sim.poke('x', 132)
      sim.evaluate
      expect(%w[a b probe_a probe_b].map { |pin| sim.peek(pin) }).to eq([8] * 4)
      plan.bytes.byteslice(native::Plan::HEADER_SIZE..)
    ensure
      sim&.close
    end
    expect(a).to eq(b)
  end

end
