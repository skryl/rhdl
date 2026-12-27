# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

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
    single_entry_claimed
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

  # Exclude the raw and normalized MLIR, staged Verilog and cached JSON
  # physically. A stale import report cannot shortcut Ruby elaboration.
  def with_raised_s1(import_dir)
    Dir.mktmpdir('sparc64_raised') do |root|
      Dir.glob('**/*.rb', base: import_dir).each do |name|
        path = File.join(root, name)
        FileUtils.mkdir_p(File.dirname(path))
        FileUtils.cp(File.join(import_dir, name), path)
      end

      top = RHDL::Examples::SPARC64::Integration::ImportLoader.load_component_class(import_dir: root)
      design = top.to_circt_design(top_name: 's1_top', fresh: true)
      expect(design.source_map.values.uniq).to eq([:generated])
      yield top, design
    end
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
    when :imported_ir_compiler, :rhdl_ir_compiler
      skip_unless_ir_compiler!
      skip_unless_circt_verilog!
      require_relative '../../../examples/sparc64/utilities/runners/ir_runner'
      dir = RHDL::Examples::SPARC64::Integration::ImportLoader.build_import_dir(fast_boot: true)
      design = if artifact.to_sym == :imported_ir_compiler
                 path = File.join(dir, '.mixed_import', 's1_top.core.mlir')
                 RHDL::Codegen::CIRCT::Design.from_mlir(File.read(path), top: 's1_top')
               else
                 with_raised_s1(dir) { |_, fresh| fresh }
               end
      plan = RHDL::Sim::Native::IR.compiled_plan(design, backend: :compile, optimize: true)
      warn("#{artifact} MLIR SHA256=#{Digest::SHA256.hexdigest(design.mlir)} plan=#{plan.model_id}") if ENV['RHDL_IMPORT_PARITY_PROGRESS'] == '1'
      factory = -> { RHDL::Sim::Native::IR::Simulator.new(plan, backend: :compile) }
      runner = RHDL::Examples::SPARC64::IrRunner.new(component_class: design, sim_factory: factory)
      build_headless_runner(mode: :ir, runner: runner)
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
    expect(result.except(:wishbone_trace)).to include(
      completed: true, timeout: false, boot_handoff_seen: true,
      single_entry_claimed: true, secondary_core_parked: true
    )
    expect(runner.mailbox_status).to eq(1)
    expect(runner.mailbox_value).to eq(expected_benchmark_value(program_name))
    expect(runner.unmapped_accesses).to be_empty

    trace = normalize_wishbone_trace(runner.wishbone_trace)
    expect(trace.length).to be >= program.min_transactions
    # The two LDSTUBs must observe different lock states. Only strand 4
    # reaches the store in the delay slot of the branch to the parking loop.
    reads = trace.select { |event| event[:op] == :read && event[:addr] == 0x1010 }
    expect(reads.map { |event| event[:read_data] >> 56 }).to eq([0, 0xff])
    [0x1020, 0x1028].each_with_index do |addr, core|
      witnesses = trace.select { |event| event[:op] == :write && event[:addr] == addr }
      expect(witnesses.map { |event| event[:write_data] & 0x3f01 }).to eq([(core << 10) | 1])
    end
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
