# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/ao486/utilities/runners/ir_runner'

RSpec.describe RHDL::Examples::AO486::IrRunner do
  it 'reuses the model across resets and delays only cache-line responses by an extra cycle' do
    signals = Hash.new(0).merge('avm_read' => 1, 'avm_address' => 0x3FFF8, 'avm_burstcount' => 8)
    sim = instance_double(RHDL::Sim::Native::IR::Simulator, evaluate: true, tick: true)
    allow(sim).to receive(:poke) { |name, value| signals[name] = value }
    allow(sim).to receive(:peek) { |name| signals[name] }
    expect(sim).to receive(:reset).twice
    expect(RHDL::Sim::Native::IR::Simulator).to receive(:new)
      .with(an_instance_of(RHDL::Sim::Native::IR::Plan), backend: :jit, input_format: :plan).once.and_return(sim)

    mlir = "hw.module @cpu(in %a: i32, out avm_address: i32) { hw.output %a : i32 }\n"
    runner = described_class.build_from_cleaned_mlir(mlir, backend: :jit)
    runner.load_bytes(0xFFFE0, [1, 2, 3, 4, 5, 6, 7, 8])
    cache_line = runner.run_fetch_trace(max_cycles: 4)
    expect(cache_line.map { |word| [word.cycle, word.address, word.word] }).to eq(
      [[2, 0xFFFE0, 0x04030201], [3, 0xFFFE4, 0x08070605]]
    )

    # Interrupt the previous burst and verify the new run starts from beat zero.
    signals['avm_burstcount'] = 1
    single = runner.run_fetch_trace(max_cycles: 2)
    expect(single.map { |word| [word.cycle, word.address, word.word] }).to eq([[1, 0xFFFE0, 0x04030201]])
  end
end
