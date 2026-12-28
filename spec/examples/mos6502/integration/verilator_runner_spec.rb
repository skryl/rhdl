# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require_relative '../../../../examples/mos6502/utilities/runners/verilator_runner'

RSpec.describe RHDL::Examples::MOS6502::VerilogRunner do
  it 'runs a program from a cold hierarchy build and reuses it with fresh state', :slow, timeout: 180 do
    Dir.mktmpdir do |dir|
      stub_const("#{described_class}::BUILD_DIR", dir)
      stub_const("#{described_class}::VERILOG_DIR", File.join(dir, 'verilog'))
      [0x2A, 0x81].each_with_index do |value, index|
        if index.positive?
          expect_any_instance_of(RHDL::Codegen::Verilog::VerilogSimulator).not_to receive(:compile_backend)
        end

        runner = described_class.new
        # LDA #value, STA $0200, JMP $8005
        runner.load_program([0xA9, value, 0x8D, 0x00, 0x02, 0x4C, 0x05, 0x80])
        runner.reset
        expect(runner.read_memory(0x0200)).to eq(0)
        runner.run_cycles(64)
        expect(runner.cpu_state.fetch(:a)).to eq(value)
        expect(runner.read_memory(0x0200)).to eq(value)
      ensure
        runner&.sim&.close
      end
    end
  end
end
