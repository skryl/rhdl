# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

require_relative '../../../../examples/ao486/utilities/import/cpu_parity_programs'
require_relative '../../../../examples/ao486/utilities/runners/verilator_runner'

RSpec.describe 'AO486 staged-Verilog Verilator compact benchmark smoke', slow: true do
  def require_program_assembler!
    skip 'llvm-mc not available' unless HdlToolchain.which('llvm-mc')
    skip 'llvm-objcopy not available' unless HdlToolchain.which('llvm-objcopy')
  end

  def verify_expected_final_state!(state, program)
    expect(state.fetch('trace_wr_hlt_in_progress')).to eq(1), "program=#{program.name}"
    expect(state.fetch('trace_wr_ready')).to eq(1), "program=#{program.name}"
    program.expected_final_registers.each do |signal_name, expected_value|
      expect(state.fetch(signal_name)).to eq(expected_value), "program=#{program.name} signal=#{signal_name}"
    end
  end

  it 'completes the compact benchmark set with the direct staged-Verilog reference frontend', timeout: 1200 do
    require_program_assembler!
    skip 'verilator not available' unless HdlToolchain.verilator_available?

    Dir.mktmpdir('ao486_reference_component') do |dir|
      runner = RHDL::Examples::AO486::VerilatorRunner.build_from_staged_verilog(
        work_dir: dir, patch_profile: :tooling
      )
      programs = RHDL::Examples::AO486::Import::CpuParityPrograms.benchmark_programs
      expect(programs).not_to be_empty
      programs.each do |program|
        program.load_into(runner)
        trace = runner.run_step_trace(max_cycles: program.max_cycles)
        expect(trace).not_to be_empty, "program=#{program.name}"
        verify_expected_final_state!(runner.run_final_state(max_cycles: program.max_cycles), program)
      end
    end
  end
end
