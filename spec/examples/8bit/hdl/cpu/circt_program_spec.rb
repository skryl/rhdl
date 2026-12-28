# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/8bit/hdl/cpu/cpu'

RSpec.describe '8-bit CPU CIRCT program execution', timeout: 120 do
  let(:program) { File.binread(File.expand_path('../../../../../examples/8bit/software/bin/conway_glider_80x24.bin', __dir__)) }
  let(:design) { RHDL::HDL::CPU::CPU.to_circt_design }

  %i[interpreter jit compiler].each do |backend|
    it "starts at the selected reset vector and accesses the display via big-endian addresses on #{backend}" do
      expect(RHDL::Codegen::CIRCT::RuntimeJSON).not_to receive(:dump_to_io)
      expect(RHDL::Codegen::CIRCT::Flatten).not_to receive(:to_flat_module)
      plan = RHDL::Sim::Native::IR.compiled_plan(design, backend: backend)
      sim = RHDL::Sim::Native::IR::Simulator.new(plan, backend: backend)
      expect(sim.effective_input_format).to eq(:plan)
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
