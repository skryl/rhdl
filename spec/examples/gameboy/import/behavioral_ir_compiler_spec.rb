# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

require_relative '../../../../examples/gameboy/utilities/tasks/run_task'
require_relative './headless_runtime_support'

RSpec.describe 'GameBoy imported design behavioral parity on Verilator and the IR compiler', slow: true do
  include GameboyImportHeadlessRuntimeSupport

  trace_cycles = Integer(ENV.fetch('RHDL_GAMEBOY_IMPORT_BEHAVIOR_TRACE_CYCLES', '16384'))
  trace_sample_every = Integer(ENV.fetch('RHDL_GAMEBOY_IMPORT_BEHAVIOR_TRACE_SAMPLE_EVERY', '128'))
  trace_compare_limit = Integer(ENV.fetch('RHDL_GAMEBOY_IMPORT_BEHAVIOR_TRACE_COMPARE_LIMIT', trace_cycles.fdiv(trace_sample_every).ceil))
  parity_legs = %i[staged normalized raised ir].freeze

  it 'matches staged and normalized sources, regenerated Verilog and native compiled simulation', timeout: 1800 do
    require_reference_tree!
    require_tool!('ghdl')
    require_tool!('circt-verilog')
    require_tool!('verilator')
    require_boot_rom!
    require_ir_compiler!

    out_dir, workspace = stable_import_dirs('gameboy_import_behavior')
    rom_bytes = RHDL::Examples::GameBoy::Tasks::RunTask.create_demo_rom
    import_gameboy!(out_dir: out_dir, workspace: workspace, emit_runtime_json: false)

    results = {}
    parity_legs.each do |leg|
      with_headless_runner(leg: leg, out_dir: out_dir) do |headless|
        results[leg] = collect_runtime_capture(
          headless,
          rom_bytes: rom_bytes,
          trace_cycles: trace_cycles,
          trace_sample_every: trace_sample_every,
          total_cycles: trace_cycles
        )
      end
      trim_ruby_heap!
    end

    # Sample the live CPU data pins too. A registered copy of DI can have
    # the previous byte even when the instruction address already matches.
    reference = results.fetch(:staged).fetch(:debug)
    expect(reference.fetch(:gb_core_cpu_di)).to be_a(Integer)
    expect(results.fetch(:ir).fetch(:debug)).to include(reference)

    failures = []
    summary_lines = []

    parity_legs.combination(2) do |lhs, rhs|
      lhs_result = results.fetch(lhs)
      rhs_result = results.fetch(rhs)
      record_trace_comparison!(
        summary_lines: summary_lines,
        failures: failures,
        lhs_name: lhs.to_s,
        lhs_trace: lhs_result.fetch(:trace),
        rhs_name: rhs.to_s,
        rhs_trace: rhs_result.fetch(:trace),
        limit: trace_compare_limit
      )
      record_video_comparison!(
        summary_lines: summary_lines,
        failures: failures,
        lhs_name: lhs.to_s,
        lhs_video: lhs_result.fetch(:video),
        rhs_name: rhs.to_s,
        rhs_video: rhs_result.fetch(:video)
      )
    end

    if failures.any?
      raise RSpec::Expectations::ExpectationNotMetError,
            "Behavior parity summary:\n" \
            "#{summary_lines.map { |line| "  - #{line}" }.join("\n")}\n" \
            "Failures:\n" \
            "#{failures.map { |line| "  - #{line}" }.join("\n")}"
    end
  end
end
