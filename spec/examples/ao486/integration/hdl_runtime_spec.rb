# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/sim/native/abi'
require_relative 'support'

RSpec.describe 'AO486 native HDL runtime', timeout: 420 do
  { circt: :arcilator, verilog: :verilator }.each do |mode, backend|
    it "executes the reset vector and BIOS on #{backend} through the headless ABI" do
      skip 'Arcilator unavailable' if mode == :circt && !HdlToolchain.arcilator_available?
      skip 'Verilator unavailable' if mode == :verilog && !HdlToolchain.verilator_available?

      runner = RHDL::Examples::AO486::HeadlessRunner.new(mode: mode, headless: true)
      runner.load_bios
      runner.run(max_cycles: 2)
      sim = runner.sim
      expect(sim).not_to be_nil
      expect(sim.is_a?(RHDL::Sim::Native::ABI::Simulator)).to be(true)
      expect(sim.runner_supported?).to be(true)
      expect(sim.runner_kind).to eq(:ao486)
      expect(sim.input_names).to include('rst_n', 'clk')
      expect(sim.output_names).to include('trace_wr_eip')
      expect(sim.peek('pipeline_inst__decode_inst__eip')).to eq(0xFFF0)
      expect(sim.runner_read_memory(0xFFFF0, 1, mapped: true)).to eq([0xEA])
      expect(sim.trace_supported?).to be(true)

      sim.trace_all_signals
      sim.trace_start
      sequence = []
      500.times do
        sim.runner_run_cycles(1)
        sim.trace_capture
        sequence << sim.peek_by_idx(sim.get_signal_idx('trace_wr_eip'))
        break if sequence.last == 0xE0A3
      end
      sim.trace_stop
      expect(sequence).to include(0xE05B, 0xE06B, 0xE071, 0xE0A3)
      expect(sim.peek('exception_inst__exc_vector')).to eq(0)
      expect(sim.trace_change_count).to be_positive
      expect(sim.trace_to_vcd).to include('$timescale', 'trace_wr_eip', '#')
    ensure
      sim&.close if sim&.respond_to?(:close)
    end
  end
end
