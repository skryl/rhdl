# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/8bit/utilities/runners/arcilator_gpu_runner'

RSpec.describe '8-bit CPU arcilator_gpu parity' do
  def run_store(backend)
    harness = RHDL::HDL::CPU::FastHarness.new(nil, sim: backend)
    harness.memory.load([0xA0, 0x55, 0x21, 0x40, 0xF0], 0) # LDI 0x55, STA 0x40, HLT
    harness.pc = 0
    harness.run(300)
    { halted: harness.halted, acc: harness.acc, pc: harness.pc, stored: harness.memory.read(0x40) }
  end

  # Compile the control program once, including on a cold simulator cache.
  before(:context) { @compiled = run_store(:compile).freeze }

  it 'checks the compiled store against the expected registers and memory' do
    expect(@compiled).to eq(halted: true, acc: 0x55, pc: 4, stored: 0x55)
  end

  # RHDL_ENABLE_ARCILATOR_GPU=1 requires execution even on an unprepared
  # host. A working toolchain runs parity without requiring the flag.
  it 'matches compiled execution or reports the missing ArcToGPU prerequisites', timeout: 180 do
    status = RHDL::Examples::CPU8Bit::ArcilatorGpuRunner.status
    if status[:ready] || ENV['RHDL_ENABLE_ARCILATOR_GPU'] == '1'
      expect(status[:ready]).to be(true), "ArcToGPU parity requested but unavailable: #{status.inspect}"
      expect(run_store(:arcilator_gpu)).to eq(@compiled)
    else
      missing = status.fetch(:missing_tools) + status.fetch(:missing_capabilities)
      expect(missing).not_to be_empty
      RSpec.configuration.reporter.message("ArcToGPU execution unavailable (#{missing.join(', ')}). Testing rejection.")
      expect { run_store(:arcilator_gpu) }.to raise_error(ArgumentError, /arcilator_gpu backend unavailable/) do |error|
        expect(error.message).to include(*missing)
      end
    end
  end
end
