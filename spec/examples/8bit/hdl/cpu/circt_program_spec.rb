# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/8bit/hdl/cpu/cpu'

RSpec.describe '8-bit CPU CIRCT program execution', timeout: 120 do
  let(:program) { File.binread(File.expand_path('../../../../../examples/8bit/software/bin/conway_glider_80x24.bin', __dir__)) }
  let(:payload) { RHDL::Sim::Native::IR.sim_json(RHDL::HDL::CPU::CPU.to_flat_circt_nodes) }

  %i[interpreter jit compiler].each do |backend|
    it "starts at the selected reset vector and accesses the display via big-endian addresses on #{backend}" do
      sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
      expect(sim.runner_load_memory(program.bytes)).to be_truthy
      expect(sim.runner_set_reset_vector(0x20)).to be_truthy
      sim.reset
      expect(sim.peek('pc_out')).to eq(0x20)
      sim.runner_run_cycles(12_000)
      expect(sim.runner_read_memory(0x800, 80 * 24)).to include('#'.ord)
      sim.reset
      expect(sim.peek('pc_out')).to eq(0x20)
    ensure
      sim&.close
    end
  end
end
