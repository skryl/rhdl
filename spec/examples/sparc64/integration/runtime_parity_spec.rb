# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/sparc64/utilities/integration/programs'

RSpec.describe 'SPARC64 staged-Verilog vs imported-RHDL runtime parity', slow: true do
  include Sparc64IntegrationSupport

  PARITY_BASELINE_ARTIFACT = :staged_verilog_verilator
  PARITY_CANDIDATE_ARTIFACTS = [
    {
      id: :staged_verilog_arcilator,
      label: 'staged Verilog -> circt-verilog -> Arcilator'
    },
    {
      id: :imported_ir_compiler,
      label: 'imported IR -> IR compiler'
    },
    {
      id: :rhdl_mlir_arcilator,
      label: 'RHDL -> to_mlir -> Arcilator'
    },
    {
      id: :rhdl_verilog_verilator,
      label: 'RHDL -> to_verilog -> Verilator'
    }
  ].freeze

  def expect_runner_parity!(program_name:, artifact:)
    candidate = build_parity_runner(artifact: artifact)
    baseline = build_parity_runner(artifact: PARITY_BASELINE_ARTIFACT)
    actual = expect_benchmark_trace!(candidate, program_name)
    reference = expect_benchmark_trace!(baseline, program_name)

    # A full matcher diff on a multi-megabyte trace obscures the first bad bus cycle.
    expect(actual.length).to eq(reference.length)
    mismatch = reference.each_index.find { |i| actual[i] != reference[i] }
    return unless mismatch

    expect(actual[mismatch]).to eq(reference[mismatch]),
      "#{program_name} #{artifact} transaction #{mismatch}: expected #{reference[mismatch]}, got #{actual[mismatch]}"
  end

  RHDL::Examples::SPARC64::Integration::Programs.all.map(&:name).each do |program_name|
    PARITY_CANDIDATE_ARTIFACTS.each do |artifact|
      it "matches exact acknowledged Wishbone traces for #{program_name} on #{artifact.fetch(:label)}", timeout: 3600 do
        skip_unless_program_toolchain!

        expect_runner_parity!(program_name: program_name, artifact: artifact.fetch(:id))
      end
    end
  end
end
