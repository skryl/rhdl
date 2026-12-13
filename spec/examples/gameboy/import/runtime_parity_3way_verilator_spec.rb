# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

require_relative './headless_runtime_support'

RSpec.describe 'GameBoy mixed import runtime parity (HeadlessRunner/VerilatorRunner/VerilatorRunner/VerilatorRunner)', slow: true do
  include GameboyImportHeadlessRuntimeSupport

  max_cycles = Integer(ENV.fetch('RHDL_GAMEBOY_VERILATOR_PARITY_MAX_CYCLES', '4000000'))
  trace_cycles = Integer(ENV.fetch('RHDL_GAMEBOY_VERILATOR_PARITY_TRACE_CYCLES', '16384'))
  trace_sample_every = Integer(ENV.fetch('RHDL_GAMEBOY_VERILATOR_PARITY_TRACE_SAMPLE_EVERY', '128'))
  trace_compare_limit = Integer(ENV.fetch('RHDL_GAMEBOY_VERILATOR_PARITY_TRACE_COMPARE_LIMIT', trace_cycles.fdiv(trace_sample_every).ceil))

  def announce_parity_phase!(label)
    return unless ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1'

    warn("[gameboy/import/runtime_parity_3way_verilator] #{label}")
  end

  it 'matches standard headless Verilator traces and video snapshots across staged source, normalized import, and raised RHDL', timeout: 3600 do
    require_reference_tree!
    require_tool!('ghdl')
    require_tool!('circt-verilog')
    require_tool!('verilator')
    require_pop_rom!
    require_boot_rom!

    enabled_legs = verilator_parity_legs
    out_dir, workspace = stable_import_dirs('gameboy_runtime_parity_verilator')
    rom_bytes = File.binread(require_pop_rom!)
    import_gameboy!(out_dir: out_dir, workspace: workspace, emit_runtime_json: false)

    results = {}
    enabled_legs.each do |leg|
      announce_parity_phase!("collecting #{leg} capture")
      results[leg] = collect_runtime_capture_isolated(
        leg: leg,
        out_dir: out_dir,
        rom_bytes: rom_bytes,
        trace_cycles: trace_cycles,
        trace_sample_every: trace_sample_every,
        total_cycles: max_cycles
      )
      trim_ruby_heap!
    end

    expect_runtime_parity!(results, limit: trace_compare_limit, cycles: max_cycles, require_frame: true)
  end
end
