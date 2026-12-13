# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

require_relative './headless_runtime_support'

RSpec.describe 'GameBoy mixed import runtime parity (Verilator, Arcilator and compiled IR)', slow: true do
  include GameboyImportHeadlessRuntimeSupport

  max_cycles = Integer(ENV.fetch('RHDL_GAMEBOY_RUNTIME_PARITY_MAX_CYCLES', '4000000'))
  trace_cycles = Integer(ENV.fetch('RHDL_GAMEBOY_RUNTIME_PARITY_TRACE_CYCLES', '16384'))
  trace_sample_every = Integer(ENV.fetch('RHDL_GAMEBOY_RUNTIME_PARITY_TRACE_SAMPLE_EVERY', '128'))
  trace_compare_limit = Integer(ENV.fetch('RHDL_GAMEBOY_RUNTIME_PARITY_TRACE_COMPARE_LIMIT', trace_cycles.fdiv(trace_sample_every).ceil))
  parity_legs = %i[staged normalized arcilator ir].freeze

  def require_non_verilator_parity_enabled!
    return if ENV['RHDL_ENABLE_NON_VERILATOR_GAMEBOY_PARITY'] == '1'

    skip 'Non-Verilator Game Boy parity backends are opt-in; set RHDL_ENABLE_NON_VERILATOR_GAMEBOY_PARITY=1 to run this spec'
  end

  def announce_parity_phase!(label)
    return unless ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1'

    warn("[gameboy/import/runtime_parity_3way] #{label}")
  end

  it 'matches standard headless traces and video snapshots across staged and normalized Verilator, Arcilator and compiled IR', timeout: 10_800 do
    require_non_verilator_parity_enabled!
    require_reference_tree!
    require_tool!('ghdl')
    require_tool!('circt-verilog')
    require_tool!('verilator')
    require_pop_rom!
    require_boot_rom!
    require_arcilator_aot_toolchain!
    require_ir_compiler!

    out_dir, workspace = stable_import_dirs('gameboy_runtime_parity')
    rom_bytes = File.binread(require_pop_rom!)
    import_gameboy!(out_dir: out_dir, workspace: workspace)

    results = {}
    parity_legs.each do |leg|
      announce_parity_phase!("collecting #{leg} capture")
      with_headless_runner(leg: leg, out_dir: out_dir) do |headless|
        results[leg] = collect_runtime_capture(
          headless,
          rom_bytes: rom_bytes,
          trace_cycles: trace_cycles,
          trace_sample_every: trace_sample_every,
          total_cycles: max_cycles
        )
      end
      trim_ruby_heap!
    end

    failures = []
    summary_lines = []

    parity_legs.each do |leg|
      video = results.fetch(leg).fetch(:video)
      summary_lines << "#{leg}: #{video_summary(video)}"
    end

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
            "Runtime parity summary:\n" \
            "#{summary_lines.map { |line| "  - #{line}" }.join("\n")}\n" \
            "Failures:\n" \
            "#{failures.map { |line| "  - #{line}" }.join("\n")}"
    end
  end
end
