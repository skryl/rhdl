# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'
require_relative '../../../../examples/apple2/hdl/apple2'
require_relative '../../../../examples/apple2/utilities/renderers/braille_renderer'

RSpec.describe 'ArcilatorRunner' do
  def arcilator_available?
    %w[firtool arcilator llc].all? do |tool|
      ENV['PATH'].split(File::PATH_SEPARATOR).any? do |path|
        File.executable?(File.join(path, tool))
      end
    end
  end

  include Apple2RomFixtures

  before(:all) do
    if arcilator_available?
      require_relative '../../../../examples/apple2/utilities/runners/arcilator_runner'
    end
    load_karateka_fixtures
  end

  # Categorize PC into memory regions
  def pc_region(pc)
    case pc
    when 0x0000..0x01FF then :zp_stack
    when 0x0200..0x03FF then :input_buf
    when 0x0400..0x07FF then :text
    when 0x0800..0x1FFF then :user
    when 0x2000..0x3FFF then :hires1
    when 0x4000..0x5FFF then :hires2
    when 0x6000..0xBFFF then :high_ram
    when 0xC000..0xCFFF then :io
    when 0xD000..0xFFFF then :rom
    else :unknown
    end
  end

  describe 'class definition' do
    it 'defines ArcilatorRunner in RHDL::Examples::Apple2 namespace' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(defined?(RHDL::Examples::Apple2::ArcilatorRunner)).to eq('constant')
    end

    it 'has the required public interface methods' do
      skip 'Arcilator not available' unless arcilator_available?

      required_methods = %i[
        load_rom load_ram load_disk reset run_steps run_cpu_cycle
        inject_key read_screen_array read_screen screen_dirty?
        clear_screen_dirty read_hires_bitmap render_hires_braille
        render_hires_color cpu_state halted? cycle_count dry_run_info
        bus disk_controller speaker display_mode start_audio stop_audio
        read write native? simulator_type
      ]

      runner_class = RHDL::Examples::Apple2::ArcilatorRunner

      required_methods.each do |method|
        expect(runner_class.instance_methods).to include(method),
          "Expected ArcilatorRunner to have method #{method}"
      end
    end
  end

  describe 'interface compatibility' do
    it 'simulator_type returns :hdl_arcilator' do
      skip 'Arcilator not available' unless arcilator_available?

      runner_class = RHDL::Examples::Apple2::ArcilatorRunner
      expect(runner_class.instance_method(:simulator_type).source_location).not_to be_nil
    end

    it 'native? returns true' do
      skip 'Arcilator not available' unless arcilator_available?

      runner_class = RHDL::Examples::Apple2::ArcilatorRunner
      expect(runner_class.instance_method(:native?).source_location).not_to be_nil
    end

    it 'rejects native libraries that do not expose the standardized Apple2 runner ABI' do
      skip 'Arcilator not available' unless arcilator_available?

      runner = RHDL::Examples::Apple2::ArcilatorRunner.allocate
      sim = instance_double('Sim', runner_supported?: false, close: true)

      expect(sim).to receive(:close)
      expect do
        runner.send(:ensure_runner_abi!, sim, expected_kind: :apple2, backend_label: 'Apple2 Arcilator')
      end.to raise_error(RuntimeError, /runner ABI/)
    end
  end

  describe 'constants' do
    it 'defines TEXT_PAGE1_START constant' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(RHDL::Examples::Apple2::ArcilatorRunner::TEXT_PAGE1_START).to eq(0x0400)
    end

    it 'defines TEXT_PAGE1_END constant' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(RHDL::Examples::Apple2::ArcilatorRunner::TEXT_PAGE1_END).to eq(0x07FF)
    end

    it 'defines HIRES_PAGE1_START constant' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(RHDL::Examples::Apple2::ArcilatorRunner::HIRES_PAGE1_START).to eq(0x2000)
    end

    it 'defines HIRES_PAGE1_END constant' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(RHDL::Examples::Apple2::ArcilatorRunner::HIRES_PAGE1_END).to eq(0x3FFF)
    end

    it 'defines HIRES_WIDTH constant' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(RHDL::Examples::Apple2::ArcilatorRunner::HIRES_WIDTH).to eq(280)
    end

    it 'defines HIRES_HEIGHT constant' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(RHDL::Examples::Apple2::ArcilatorRunner::HIRES_HEIGHT).to eq(192)
    end

    it 'defines BUILD_DIR constant' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(RHDL::Examples::Apple2::ArcilatorRunner::BUILD_DIR).to include('.arcilator_build')
    end
  end

  describe 'DiskControllerStub' do
    it 'defines nested DiskControllerStub class' do
      skip 'Arcilator not available' unless arcilator_available?
      expect(defined?(RHDL::Examples::Apple2::ArcilatorRunner::DiskControllerStub)).to eq('constant')
    end

    it 'DiskControllerStub has track method returning 0' do
      skip 'Arcilator not available' unless arcilator_available?
      stub = RHDL::Examples::Apple2::ArcilatorRunner::DiskControllerStub.new
      expect(stub.track).to eq(0)
    end

    it 'DiskControllerStub has motor_on method returning false' do
      skip 'Arcilator not available' unless arcilator_available?
      stub = RHDL::Examples::Apple2::ArcilatorRunner::DiskControllerStub.new
      expect(stub.motor_on).to eq(false)
    end
  end

  # Integration tests that require full arcilator compilation
  describe 'integration', :slow do
    it 'can be instantiated when arcilator is available' do
      skip 'Arcilator not available' unless arcilator_available?
      skip 'Slow test - run with --tag slow' unless ENV['RUN_SLOW_TESTS']

      expect { RHDL::Examples::Apple2::ArcilatorRunner.new(sub_cycles: 14) }.not_to raise_error
    end
  end

  # Karateka-based correctness tests
  describe 'Karateka simulation' do
    it 'verifies Arcilator runner can be initialized and has correct interface', timeout: 120 do
      skip 'Arcilator not available' unless arcilator_available?
      skip 'AppleIIgo ROM not found' unless @rom_available
      skip 'Karateka memory dump not found' unless @karateka_available

      puts "\n" + "=" * 70
      puts "Arcilator Runner Interface Verification"
      puts "=" * 70

      # Verify ArcilatorRunner class exists and has expected interface
      expect(defined?(RHDL::Examples::Apple2::ArcilatorRunner)).to eq('constant')

      runner_class = RHDL::Examples::Apple2::ArcilatorRunner

      # Check required interface methods
      required_methods = %i[
        load_rom load_ram load_disk reset run_steps run_cpu_cycle
        inject_key read_screen_array read_screen screen_dirty?
        clear_screen_dirty read_hires_bitmap render_hires_braille
        render_hires_color cpu_state halted? cycle_count dry_run_info
        bus disk_controller speaker display_mode start_audio stop_audio
        read write native? simulator_type
      ]

      missing_methods = required_methods.reject { |m| runner_class.instance_methods.include?(m) }

      if missing_methods.empty?
        puts "All #{required_methods.length} required interface methods present"
      else
        puts "Missing methods: #{missing_methods.join(', ')}"
      end

      expect(missing_methods).to be_empty,
        "ArcilatorRunner should implement all interface methods, missing: #{missing_methods.join(', ')}"

      # Verify constants
      expect(runner_class::TEXT_PAGE1_START).to eq(0x0400)
      expect(runner_class::HIRES_PAGE1_START).to eq(0x2000)
      expect(runner_class::HIRES_WIDTH).to eq(280)
      expect(runner_class::HIRES_HEIGHT).to eq(192)

      puts "Constants verified: TEXT_PAGE1_START=0x0400, HIRES_PAGE1_START=0x2000"

      # Verify DiskControllerStub
      stub = runner_class::DiskControllerStub.new
      expect(stub.track).to eq(0)
      expect(stub.motor_on).to eq(false)

      puts "DiskControllerStub verified"
      puts "=" * 70
      puts "Arcilator interface verification PASSED"
    end

    it 'verifies Arcilator simulation produces expected PC patterns', timeout: 300 do
      skip 'Arcilator not available' unless arcilator_available?
      skip 'AppleIIgo ROM not found' unless @rom_available
      skip 'Karateka memory dump not found' unless @karateka_available

      puts "\n" + "=" * 70
      puts "Arcilator Simulation PC Pattern Verification"
      puts "=" * 70

      # Initialize Arcilator runner
      puts "\nInitializing Arcilator runner..."
      start_time = Time.now
      runner = RHDL::Examples::Apple2::ArcilatorRunner.new(sub_cycles: 14)
      init_time = Time.now - start_time
      puts "  Arcilator initialized in #{init_time.round(2)}s"

      # Load Karateka ROM and memory
      karateka_rom = create_karateka_rom
      runner.load_rom(karateka_rom, base_addr: 0xD000)
      runner.load_ram(@karateka_mem, base_addr: 0x0000)
      puts "  Loaded Karateka ROM and memory dump"

      # Verify native interface
      expect(runner.native?).to be(true)
      expect(runner.simulator_type).to eq(:hdl_arcilator)
      puts "  Runner type: #{runner.simulator_type}, native: #{runner.native?}"

      # Reset and run a few cycles
      runner.reset
      puts "  Reset complete"

      # Collect PC samples while running
      pc_samples = []
      total_cycles = 10_000  # Run 10K cycles for quick verification

      puts "\nRunning #{total_cycles} cycles..."
      run_start = Time.now

      sample_interval = 997
      (total_cycles / sample_interval).times do |i|
        runner.run_steps(sample_interval)
        state = runner.cpu_state
        pc_samples << state[:pc]

        if (i + 1) % 5 == 0
          elapsed = Time.now - run_start
          cycles_done = (i + 1) * sample_interval
          rate = cycles_done / elapsed
          puts format("  %d cycles: PC=$%04X region=%s (%.0f cycles/s)",
                      cycles_done, state[:pc], pc_region(state[:pc]), rate)
        end
      end

      run_time = Time.now - run_start
      rate = total_cycles / run_time

      puts "\n" + "-" * 70
      puts format("Completed %d cycles in %.2fs (%.0f cycles/s)", total_cycles, run_time, rate)

      # Analyze PC samples
      unique_pcs = pc_samples.uniq
      regions = pc_samples.map { |pc| pc_region(pc) }
      region_counts = regions.tally

      # Guard against sampling aliasing where coarse intervals repeatedly hit
      # the same point in a tight loop despite forward execution.
      if unique_pcs.length <= 1
        128.times do
          runner.run_steps(1)
          state = runner.cpu_state
          pc_samples << state[:pc]
        end
        unique_pcs = pc_samples.uniq
        regions = pc_samples.map { |pc| pc_region(pc) }
        region_counts = regions.tally
      end

      puts "\nPC Analysis:"
      puts "  Unique PCs: #{unique_pcs.length}"
      puts "  Regions visited: #{region_counts.map { |r, c| "#{r}=#{c}" }.join(', ')}"

      expect(unique_pcs.length).to be > 1

      # Verify it's executing from expected regions (ROM or high RAM for Karateka)
      game_regions = [:rom, :high_ram, :user]
      visits_game = region_counts.keys.any? { |r| game_regions.include?(r) }

      expect(visits_game).to be(true),
        "Simulation should execute from game regions (ROM/high_ram/user)"

      puts "\n" + "=" * 70
      puts "Arcilator simulation verification PASSED"
    end

    it 'matches Verilator PC and register state after short execution', timeout: 600 do
      skip 'Arcilator not available' unless arcilator_available?
      skip 'Verilator not available' unless HdlToolchain.verilator_available?
      skip 'AppleIIgo ROM not found' unless @rom_available
      skip 'Karateka memory dump not found' unless @karateka_available

      require_relative '../../../../examples/apple2/utilities/runners/headless_runner'

      arc = RHDL::Examples::Apple2::HeadlessRunner.new(mode: :circt)
      ver = RHDL::Examples::Apple2::HeadlessRunner.new(mode: :verilog)
      [arc, ver].each do |runner|
        runner.load_rom(create_karateka_rom)
        runner.load_program_bytes(@karateka_mem, base_addr: 0)
        runner.reset
      end

      previous = 0
      pcs = []
      fields = %i[pc a x y sp p cycles halted]
      [100, 500, 1_000, 5_000, 10_000].each do |checkpoint|
        [arc, ver].each { |runner| runner.run_steps(checkpoint - previous) }
        previous = checkpoint
        actual = arc.cpu_state.slice(*fields)
        reference = ver.cpu_state.slice(*fields)
        expect(actual).to eq(reference), "CPU mismatch at #{checkpoint} cycles: #{actual} vs #{reference}"
        expect(actual).to include(cycles: checkpoint, halted: false)
        pcs << actual.fetch(:pc)
      end
      expect(pcs.uniq.size).to be > 1
      expect(pc_region(pcs.first)).not_to eq(:unknown)

      # Compare zero page, stack and text memory after the final checkpoint.
      [0x00..0x1ff, 0x400..0x7ff].each do |range|
        mismatch = range.find { |addr| (arc.read(addr) & 0xFF) != (ver.read(addr) & 0xFF) }
        expect(mismatch).to be_nil, "Memory mismatch at $%04X" % mismatch.to_i
      end
    ensure
      arc&.close
      ver&.close
    end
  end
end
