# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'
require 'open3'
require 'tmpdir'

RSpec.describe 'CIRCT combinational feedback', timeout: 30 do
  let(:ir) { RHDL::Codegen::CIRCT::IR }

  def simulate(mlir, inputs)
    design = RHDL::Codegen::CIRCT::Design.from_mlir(mlir)
    from_plan = trace_feedback(design, inputs)
    expect(trace_feedback(design.runtime_json, inputs)).to eq(from_plan)
    from_plan
  end

  def trace_feedback(payload, inputs)
    sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: :interpreter)
    inputs.map do |a, b|
      sim.poke('a', a)
      sim.poke('b', b)
      sim.evaluate
      sim.peek('out')
    end
  ensure
    sim&.close
  end

  def write_bits(shared: false)
    word = ir::Signal.new(name: 'word', width: 2)
    ports = %w[a b].map { |name| ir::Port.new(name: name, direction: :in, width: 1) }
    result = ports.each_with_index.reduce(word) do |prior, (port, bit)|
      select = ir::Signal.new(name: port.name, width: 1)
      one, zero = yield prior, bit
      ir::Mux.new(condition: select, when_true: one, when_false: zero, width: 2)
    end
    mod = ir::ModuleOp.new(
      name: 'decode', ports: ports + [ir::Port.new(name: 'out', direction: :out, width: 2)],
      nets: [ir::Net.new(name: 'word', width: 2)], regs: [], processes: [],
      assigns: [
        ir::Assign.new(target: 'word', expr: result),
        ir::Assign.new(target: 'out', expr: shared ? word : word.dup)
      ]
    )
    RHDL::Codegen::CIRCT::MLIR.generate(mod)
  end

  def check_decoder(mlir)
    expect(simulate(mlir, [[0, 0], [1, 0], [0, 1], [1, 1]])).to eq([0, 1, 2, 3])
    return unless HdlToolchain.which('arcilator')

    Dir.mktmpdir('decode') do |dir|
      _, errors, status = Open3.capture3('arcilator', '-o', File.join(dir, 'decode.ll'), stdin_data: mlir)
      expect(status).to be_success, errors
    end
  end

  it 'removes dead feedback after masked writes cover every bit' do
    check_decoder(write_bits do |prior, bit|
      mask = ir::Literal.new(value: 1 << bit, width: 2)
      keep = ir::Literal.new(value: 3 ^ mask.value, width: 2)
      cleared = ir::BinaryOp.new(op: :&, left: prior, right: keep, width: 2)
      [ir::BinaryOp.new(op: :|, left: cleared, right: mask, width: 2), cleared]
    end)
  end

  it 'removes dead feedback when each slice of a word is replaced' do
    check_decoder(write_bits do |prior, bit|
      other = 1 - bit
      kept = ir::Slice.new(base: prior, range: (other..other), width: 1)
      [1, 0].map do |value|
        fresh = ir::Literal.new(value: value, width: 1)
        ir::Concat.new(parts: bit.zero? ? [kept, fresh] : [fresh, kept], width: 2)
      end
    end)
  end

  it 'keeps a held bit when a second write overwrites only the other bit' do
    mlir = write_bits(shared: true) do |prior, bit|
      low = ir::Slice.new(base: prior, range: (0..0), width: 1)
      if bit.zero?
        [ir::Literal.new(value: 1, width: 2), prior]
      else
        [1, 0].map do |high|
          ir::Concat.new(parts: [ir::Literal.new(value: high, width: 1), low], width: 2)
        end
      end
    end
    expect(simulate(mlir, [[0, 1], [1, 0], [0, 1], [0, 0]])).to eq([2, 1, 3, 1])
  end

  it 'retains reset priority after one-bit latch muxes fold to AND and OR' do
    mlir = <<~MLIR
      hw.module @latch(in %a: i1, in %b: i1, out out: i1) {
        %on = hw.constant true
        %allow = comb.xor %b, %on : i1
        %set = comb.or %a, %held : i1
        %held = comb.and %allow, %set : i1
        hw.output %held : i1
      }
    MLIR
    vectors = [[1, 0], [0, 0], [1, 1], [0, 0], [1, 0], [0, 1]]
    expect(simulate(mlir, vectors)).to eq([1, 1, 0, 0, 1, 0])
    raised = RHDL::Codegen.raise_circt_components(mlir, strict: true)
    expect(raised).to be_success
    rebuilt = raised.components.fetch('latch').to_circt_design(fresh: true)
    expect(trace_feedback(rebuilt, vectors)).to eq([1, 1, 0, 0, 1, 0])
    unstable = mlir.sub('comb.or %a, %held', 'comb.xor %a, %held')
    expect { RHDL::Codegen::CIRCT::Design.from_mlir(unstable).flat }
      .to raise_error(RHDL::Codegen::CIRCT::TypedView::Unsupported, /combinational cycle/)
  end

  it 'retains a real hold path through nested muxes when importing an internal wire' do
    mlir = <<~MLIR
      hw.module @latch(in %a: i1, in %b: i1, out out: i1) {
        %on = hw.constant true
        %off = hw.constant false
        %set = comb.mux %a, %on, %held : i1
        %held = comb.mux %b, %off, %set : i1
        hw.output %held : i1
      }
    MLIR
    expect(simulate(mlir, [[1, 0], [0, 0], [1, 1], [0, 0]])).to eq([1, 1, 0, 0])
  end
end
