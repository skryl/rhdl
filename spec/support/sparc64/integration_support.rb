# frozen_string_literal: true

module Sparc64IntegrationSupport
  MAILBOX_STATUS_ADDR = 0x0000_0000_0000_1000
  MAILBOX_VALUE_ADDR = 0x0000_0000_0000_1008
  PROGRAM_BASE = 0x0001_0000
  STACK_TOP = 0x0002_0000

  EXPECTED_BENCHMARK_VALUES = {
    prime_sieve: 0xA0,
    mandelbrot: 0xFFF0,
    game_of_life: 0x2
  }.freeze

  REQUIRED_HEADLESS_METHODS = %i[
    sim
    close
    trace_supported?
    load_benchmark
    reset
    run_until_complete
    read_memory
    write_memory
    wishbone_trace
    mailbox_status
    mailbox_value
    unmapped_accesses
  ].freeze

  REQUIRED_BACKEND_METHODS = %i[
    sim
    reset!
    load_images
    run_until_complete
    read_memory
    write_memory
    wishbone_trace
    mailbox_status
    mailbox_value
    unmapped_accesses
  ].freeze

  REQUIRED_RUN_RESULT_KEYS = %i[
    completed
    cycles
    boot_handoff_seen
    secondary_core_parked
  ].freeze

  REQUIRED_EVENT_KEYS = %i[
    cycle
    op
    addr
    sel
    write_data
    read_data
  ].freeze

  def self.included(group)
    group.after do
      # Do not keep simulator memories alive until a later garbage collection.
      @sparc64_runners&.reverse_each(&:close)
    end
  end

  def expect_runner_contract!(runner)
    expect(runner).to respond_to(*REQUIRED_HEADLESS_METHODS)
    expect(runner.runner).to respond_to(*REQUIRED_BACKEND_METHODS)
  end

  def skip_unless_ir_compiler!
    skip 'IR compiler backend unavailable' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE
  end

  def skip_unless_verilator!
    skip 'Verilator not available' unless HdlToolchain.verilator_available?
  end

  def skip_unless_arcilator!
    skip 'circt-opt not available' unless HdlToolchain.which('circt-opt')
    skip 'arcilator not available' unless HdlToolchain.which('arcilator')
  end

  def skip_unless_circt_verilog!
    skip 'circt-verilog not available' unless HdlToolchain.which('circt-verilog')
  end

  def skip_unless_firtool!
    skip 'firtool not available' unless HdlToolchain.which('firtool')
  end

  def skip_unless_arcilator_jit!
    skip_unless_arcilator!
    skip 'clang++ not available' unless HdlToolchain.which('clang++')
    skip 'llvm-link not available' unless HdlToolchain.which('llvm-link')
    skip 'lli not available' unless HdlToolchain.which('lli')
  end

  def skip_unless_program_toolchain!
    skip 'llvm-mc not available' unless HdlToolchain.which('llvm-mc')
    skip 'ld.lld not available' unless HdlToolchain.which('ld.lld')
    skip 'llvm-objcopy not available' unless HdlToolchain.which('llvm-objcopy')
  end

  def sparc64_benchmark_names
    EXPECTED_BENCHMARK_VALUES.keys
  end

  def expected_benchmark_value(name)
    EXPECTED_BENCHMARK_VALUES.fetch(name.to_sym)
  end

  def build_parity_runner(artifact:)
    case artifact.to_sym
    when :staged_verilog_verilator
      skip_unless_verilator!
      build_headless_runner(mode: :verilog, verilator_source: :staged_verilog)
    when :staged_verilog_arcilator
      skip_unless_arcilator!
      skip_unless_circt_verilog!
      build_headless_runner(mode: :arcilator, sim: :compile, arcilator_source: :staged_verilog)
    when :imported_ir_compiler
      skip_unless_ir_compiler!
      build_headless_runner(mode: :ir, sim: :compile, compile_mode: :rustc)
    when :rhdl_mlir_arcilator
      skip_unless_arcilator!
      build_headless_runner(mode: :arcilator, sim: :compile, arcilator_source: :rhdl_mlir)
    when :rhdl_verilog_verilator
      skip_unless_verilator!
      skip_unless_firtool!
      build_headless_runner(mode: :verilog, verilator_source: :rhdl_verilog)
    else
      raise ArgumentError, "Unknown SPARC64 parity artifact #{artifact.inspect}"
    end
  end

  def build_headless_runner(mode:, sim: nil, **kwargs)
    args = { mode: mode }
    args[:sim] = sim if sim
    args.merge!(kwargs)
    runner = sparc64_headless_runner_class.new(**args)
    (@sparc64_runners ||= []) << runner
    runner
  end

  # Equal traces alone cannot distinguish two good runs from two empty or
  # identically truncated ones. Check each runner against the software result.
  def expect_benchmark_trace!(runner, program_name)
    expect_runner_contract!(runner)
    program = RHDL::Examples::SPARC64::Integration::Programs.fetch(program_name)
    runner.load_benchmark(program_name)
    result = normalize_run_result(
      runner.run_until_complete(max_cycles: program.max_cycles, batch_cycles: 100_000)
    )
    expect(result).to include(completed: true, boot_handoff_seen: true, secondary_core_parked: true)
    expect(runner.mailbox_status).to eq(1)
    expect(runner.mailbox_value).to eq(expected_benchmark_value(program_name))
    expect(runner.unmapped_accesses).to be_empty

    trace = normalize_wishbone_trace(runner.wishbone_trace)
    expect(trace.length).to be >= 8
    dram = PROGRAM_BASE...RHDL::Examples::SPARC64::Integration::FLASH_BOOT_BASE
    expect(trace.any? { |event| dram.cover?(event[:addr]) }).to be(true)
    expect(trace.any? { |event| event[:addr] == MAILBOX_STATUS_ADDR }).to be(true)
    expect(trace.any? { |event| event[:addr] == MAILBOX_VALUE_ADDR }).to be(true)
    trace
  end

  def benchmark_handoff_trace(trace)
    events = normalize_wishbone_trace(trace)
    start_index = events.index do |event|
      addr = event.fetch(:addr).to_i
      addr >= PROGRAM_BASE && addr < RHDL::Examples::SPARC64::Integration::FLASH_BOOT_BASE
    end
    return [] unless start_index

    events[start_index..]
  end

  def normalize_run_result(result)
    data =
      case result
      when Hash
        result
      when nil
        {}
      else
        result.respond_to?(:to_h) ? result.to_h : {}
      end

    data.each_with_object({}) do |(key, value), acc|
      acc[key.to_sym] = value
    end
  end

  def normalize_wishbone_trace(trace)
    Array(trace).map { |event| normalize_wishbone_event(event) }
  end

  def normalize_wishbone_event(event)
    REQUIRED_EVENT_KEYS.each_with_object({}) do |key, acc|
      acc[key] = event_value(event, key)
    end
  end

  def event_value(event, key)
    return event.fetch(key) if event.is_a?(Hash) && event.key?(key)
    return event.fetch(key.to_s) if event.is_a?(Hash) && event.key?(key.to_s)
    return event.public_send(key) if event.respond_to?(key)
    return event[key] if event.respond_to?(:[])

    nil
  end

  def sparc64_headless_runner_class
    require_relative '../../../examples/sparc64/utilities/runners/headless_runner'
    RHDL::Examples::SPARC64::HeadlessRunner
  end
end
