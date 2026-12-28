# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/gameboy/utilities/import/ir_runner'

module RHDL::SpecFixtures
  class ImportedGameBoyReset < RHDL::HDL::SequentialComponent
    include RHDL::DSL::Behavior
    include RHDL::DSL::Sequential

    input :clk_sys
    input :reset
    input :ce
    output :lcd_clkena
    output :lcd_data_gb, width: 2
    output :elapsed, width: 8
    output :enabled

    behavior do
      lcd_clkena <= ce
      lcd_data_gb <= lit(0, width: 2)
    end
    sequential clock: :clk_sys, reset: :reset, reset_values: { elapsed: 0, enabled: 0 } do
      elapsed <= elapsed + lit(1, width: 8)
      enabled <= ce
    end
  end
end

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
      expect(RHDL::Sim::Native::IR).not_to receive(:sim_json) if args[:mlir]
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

  it 'uses the imported clock and reset sequence for precompiled designs, including a second reset' do
    json = RHDL::SpecFixtures::ImportedGameBoyReset.to_circt_runtime_json
    runner = described_class.new(runtime_json: json, backend: :interpreter)
    2.times do
      runner.reset
      expect(runner.cycle_count).to eq(0)
      expect(runner.peek('elapsed')).to eq(100)
      runner.run_steps(1)
      expect(runner.peek('enabled')).to eq(1)
      runner.run_steps(2)
      expect(runner.peek('elapsed')).to eq(103)
      expect(runner.peek('enabled')).to eq(0)
    end
  ensure
    runner&.close
  end

  it 'rejects a width mismatch in imported MLIR before simulation' do
    expect {
      described_class.new(mlir: assembly.sub('pins : i8', 'pins : i2'), backend: :interpreter)
    }.to raise_error(ArgumentError, /CIRCT verification failed/)
  end
end
