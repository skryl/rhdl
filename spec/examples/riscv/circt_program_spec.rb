# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../examples/riscv/hdl/cpu'

RSpec.describe 'CIRCT RISC-V register file', timeout: 120 do
  let(:design) { RHDL::Examples::RISCV::CPU.to_circt_design }
  let(:kernel) { File.binread(File.expand_path('../../../examples/riscv/software/bin/xv6_kernel.bin', __dir__)) }

  %i[interpreter jit compiler].each do |backend|
    it "saves the pre-jump return address and resets at the xv6 entry point on #{backend}" do
      expect(RHDL::Sim::Native::IR).not_to receive(:sim_json)
      plan = RHDL::Sim::Native::IR.compiled_plan(design, backend: backend)
      sim = RHDL::Sim::Native::IR::Simulator.new(plan, backend: backend)
      expect(sim.runner_load_memory(kernel.bytes, 0x8000_0000)).to be_truthy
      expect(sim.runner_set_reset_vector(0x8000_0000)).to be_truthy
      sim.reset
      expect(sim.peek('debug_pc')).to eq(0x8000_0000)
      sim.runner_run_cycles(7)
      expect(sim.peek('debug_pc')).to eq(0x8000_001c)
      sim.runner_run_cycles(2)
      expect(sim.peek('debug_pc')).to eq(0x8000_00c4)
      expect(sim.peek('data_wdata')).to eq(0x8000_0020)
      sim.runner_run_cycles(1)
      expect(sim.runner_read_memory(0x8000_c3fc, 4)).to eq([0x20, 0, 0, 0x80])
      sim.reset
      expect(sim.peek('debug_pc')).to eq(0x8000_0000)
    ensure
      sim&.close
    end
  end
end
