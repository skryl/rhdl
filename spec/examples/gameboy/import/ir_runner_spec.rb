# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/gameboy/utilities/import/ir_runner'

RSpec.describe RHDL::Examples::GameBoy::Import::IrRunner do
  let(:assembly) do
    <<~MLIR
      hw.module @gb(in %JOYSTICK : i8, out pins : i8) {
        hw.output %JOYSTICK : i8
      }
    MLIR
  end

  it 'uses the same verified design for imported MLIR and tool-free compiled JSON' do
    design = RHDL::Codegen::CIRCT::Design.from_mlir(assembly, top: 'gb')
    json = design.runtime_json(compact_exprs: true)
    [{ mlir: assembly }, { runtime_json: json }, { runtime_json: JSON.parse(json) }].each do |args|
      if args[:runtime_json]
        expect(RHDL::Codegen::CIRCT::Verifier).not_to receive(:verify!)
      end
      runner = described_class.new(**args, backend: :interpreter)
      expect(runner.input_ports).to eq(['JOYSTICK'])
      expect(runner.output_ports).to eq(['pins'])
      expect(runner.peek('pins')).to eq(255)
    ensure
      runner&.close
    end
  end

  it 'rejects a width mismatch in imported MLIR before simulation' do
    expect {
      described_class.new(mlir: assembly.sub('pins : i8', 'pins : i2'), backend: :interpreter)
    }.to raise_error(ArgumentError, /CIRCT verification failed/)
  end
end
