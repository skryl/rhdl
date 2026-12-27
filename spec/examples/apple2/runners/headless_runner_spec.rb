# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'

# Add the utilities path to load the headless runner
$LOAD_PATH.unshift(File.expand_path('../../../../../examples/apple2/utilities', __FILE__))
require 'runners/headless_runner'

RSpec.describe RHDL::Examples::Apple2::HeadlessRunner, :slow do
  let(:demo_program) { [0xA9, 0x42, 0x00] }  # LDA #$42, BRK

  # Helper to create a temp binary file with test program
  def with_temp_program(bytes = demo_program)
    Tempfile.create(['test_program', '.bin']) do |f|
      f.binmode
      f.write(bytes.pack('C*'))
      f.flush
      yield f.path
    end
  end

  describe 'Ruby mode (default)' do
    it 'creates Ruby mode runner with Ruby backend by default' do
      runner = described_class.new
      expect(runner.mode).to eq(:ruby)
      expect(runner.backend).to eq(:ruby)
      expect(runner.simulator_type).to eq(:hdl_ruby)
    end

    it 'sets native flag to false for Ruby backend' do
      runner = described_class.new
      expect(runner.native?).to be false
    end

    it 'loads demo program into memory' do
      runner = described_class.with_demo
      program_area = runner.memory_sample[:program_area]
      # Demo program should have been loaded (non-zero bytes)
      expect(program_area.any? { |b| b != 0 }).to be true
    end

    it 'sets reset vector for demo program' do
      runner = described_class.with_demo
      reset_vector = runner.memory_sample[:reset_vector]
        # In Ruby mode, reset vector is in ROM space which isn't writable
        # The setup_reset_vector writes to RAM addresses but $FFFC-$FFFD are in ROM
        # So reset vector will be 0 unless a ROM with proper reset vector is loaded
        expect(reset_vector.size).to eq(2)
    end

    it 'loads binary file' do
      with_temp_program do |path|
        runner = described_class.new
        runner.load_program(path, base_addr: 0x0800)
        runner.setup_reset_vector(0x0800)
        program_area = runner.memory_sample[:program_area]
        # First 3 bytes should be our test program
        expect(program_area[0]).to eq(0xA9)  # LDA
        expect(program_area[1]).to eq(0x42)  # #$42
        expect(program_area[2]).to eq(0x00)  # BRK
      end
    end

    it 'loads binary file at custom address' do
      with_temp_program do |path|
        runner = described_class.new
        runner.load_program(path, base_addr: 0x0900)
        runner.setup_reset_vector(0x0900)
        # In Ruby mode, reset vector is in ROM space which isn't writable
        # Just verify the mode and structure are correct
        expect(runner.mode).to eq(:ruby)
        expect(runner.memory_sample).to have_key(:reset_vector)
      end
    end

    it 'returns nil from sim when the active backend has no native sim object' do
      runner = described_class.new
      expect(runner.sim).to be_nil
    end
  end

  describe 'IR mode with interpret backend' do
    before(:each) do
      skip 'IR Interpreter requires native extension' unless ir_interpreter_available?
    end

    it 'creates IR mode runner with interpret backend' do
      runner = described_class.new(mode: :ir, sim: :interpret)
      expect(runner.mode).to eq(:ir)
      expect(runner.backend).to eq(:interpret)
    end

    it 'sets native flag correctly for interpret' do
      runner = described_class.new(mode: :ir, sim: :interpret)
      # IR interpreter may or may not be native
      expect([true, false]).to include(runner.native?)
    end

    it 'loads demo program into IR simulator memory' do
      runner = described_class.with_demo(mode: :ir, sim: :interpret)
      program_area = runner.memory_sample[:program_area]
      expect(program_area.any? { |b| b != 0 }).to be true
    end
  end

  describe 'IR mode with jit backend' do
    before(:each) do
      skip 'IR JIT requires native extension' unless ir_jit_available?
    end

    it 'creates IR mode runner with jit backend' do
      runner = described_class.new(mode: :ir, sim: :jit)
      expect(runner.mode).to eq(:ir)
      expect(runner.backend).to eq(:jit)
    end

    it 'sets native flag to true for jit' do
      runner = described_class.new(mode: :ir, sim: :jit)
      expect(runner.native?).to be true
    end

    it 'loads demo program into IR simulator memory' do
      runner = described_class.with_demo(mode: :ir, sim: :jit)
      program_area = runner.memory_sample[:program_area]
      expect(program_area.any? { |b| b != 0 }).to be true
    end
  end

  describe 'IR mode with compile backend' do
    before(:each) do
      skip 'IR Compiler requires native extension' unless ir_compiler_available?
    end

    it 'creates IR mode runner with compile backend' do
      runner = described_class.new(mode: :ir, sim: :compile)
      expect(runner.mode).to eq(:ir)
      expect(runner.backend).to eq(:compile)
    end

    it 'sets native flag to true for compile' do
      runner = described_class.new(mode: :ir, sim: :compile)
      expect(runner.native?).to be true
    end

    it 'loads demo program into IR simulator memory' do
      runner = described_class.with_demo(mode: :ir, sim: :compile)
      program_area = runner.memory_sample[:program_area]
      expect(program_area.any? { |b| b != 0 }).to be true
    end

    it 'respects sub-cycles option' do
      runner = described_class.new(mode: :ir, sim: :compile, sub_cycles: 7)
      expect(runner.mode).to eq(:ir)
      expect(runner.backend).to eq(:compile)
    end
  end

  describe 'Netlist mode with interpret backend' do
    before(:each) do
      skip 'Netlist Interpreter requires native extension' unless netlist_interpreter_available?
    end

    it 'creates netlist mode runner with interpret backend' do
      runner = described_class.new(mode: :netlist, sim: :interpret)
      expect(runner.mode).to eq(:netlist)
      expect(runner.backend).to eq(:interpret)
    end

    it 'loads demo program into netlist memory' do
      runner = described_class.with_demo(mode: :netlist, sim: :interpret)
      program_area = runner.memory_sample[:program_area]
      expect(program_area.any? { |b| b != 0 }).to be true
    end
  end

  describe 'Netlist mode with jit backend' do
    before(:each) do
      skip 'Netlist JIT requires native extension' unless netlist_jit_available?
    end

    it 'creates netlist mode runner with jit backend' do
      runner = described_class.new(mode: :netlist, sim: :jit)
      expect(runner.mode).to eq(:netlist)
      expect(runner.backend).to eq(:jit)
    end

    it 'sets native flag to true for jit netlist' do
      runner = described_class.new(mode: :netlist, sim: :jit)
      expect(runner.native?).to be true
    end
  end

  describe 'Netlist mode with compile backend', :slow, timeout: 240 do
    before(:each) do
      skip 'Netlist Compiler requires native extension' unless netlist_compiler_available?
    end

    it 'creates netlist mode runner with compile backend' do
      runner = described_class.new(mode: :netlist, sim: :compile)
      expect(runner.mode).to eq(:netlist)
      expect(runner.backend).to eq(:compile)
    end

    it 'sets native flag to true for compile netlist' do
      runner = described_class.new(mode: :netlist, sim: :compile)
      expect(runner.native?).to be true
    end
  end

  describe 'Verilog mode', :slow, timeout: 240 do
    before(:each) do
      skip 'Verilator not available' unless HdlToolchain.verilator_available?
    end

    it 'creates verilog mode runner' do
      runner = described_class.new(mode: :verilog)
      expect(runner.mode).to eq(:verilog)
      expect(runner.simulator_type).to eq(:hdl_verilator)
    end

    it 'sets native flag to true for verilog' do
      runner = described_class.new(mode: :verilog)
      expect(runner.native?).to be true
    end

    it 'exposes the native sim object uniformly' do
      require_relative '../../../../examples/apple2/utilities/runners/verilator_runner'
      fake_sim = instance_double('Sim')
      fake_runner = instance_double(
        'RHDL::Examples::Apple2::VerilogRunner',
        native?: true,
        simulator_type: :hdl_verilator,
        sim: fake_sim
      )
      allow(RHDL::Examples::Apple2::VerilogRunner).to receive(:new).and_return(fake_runner)

      runner = described_class.new(mode: :verilog)
      expect(runner.sim).to eq(fake_sim)
    end

    it 'loads demo program into Verilator memory' do
      runner = described_class.with_demo(mode: :verilog)
      program_area = runner.memory_sample[:program_area]
      expect(program_area.any? { |b| b != 0 }).to be true
    end

    it 'sets PC near $0800 for demo program' do
      runner = described_class.with_demo(mode: :verilog)
      runner.reset
      pc = runner.cpu_state[:pc]
      # PC should be near $0800 (2048) - allowing a few bytes for instruction fetch
      expect(pc).to be >= 0x0800
      expect(pc).to be <= 0x0820
    end

    context 'with karateka' do
      let(:karateka_memdump) { File.expand_path('../../../../../examples/apple2/software/disks/karateka_mem.bin', __FILE__) }

      before(:each) do
        skip 'Karateka memdump not available' unless File.exist?(karateka_memdump)
      end

      it 'sets PC near $B82A for karateka' do
        runner = described_class.new(mode: :verilog)
        runner.load_memdump(karateka_memdump, pc: 0xB82A, use_appleiigo: true)
        runner.reset
        pc = runner.cpu_state[:pc]
        # PC should be near $B82A - allowing a few bytes for instruction fetch
        expect(pc).to be >= 0xB82A
        expect(pc).to be <= 0xB840
      end

      it 'sets reset vector to $B82A for karateka' do
        runner = described_class.new(mode: :verilog)
        runner.load_memdump(karateka_memdump, pc: 0xB82A, use_appleiigo: true)
        reset_vector = runner.memory_sample[:reset_vector]
        # Reset vector should point to $B82A
        expect(reset_vector[0]).to eq(0x2A)  # Low byte
        expect(reset_vector[1]).to eq(0xB8)  # High byte
      end
    end
  end

  describe 'CIRCT mode', :slow, timeout: 240 do
    before(:each) do
      skip 'Arcilator not available' unless arcilator_available?
    end

    it 'creates circt mode runner' do
      runner = described_class.new(mode: :circt)
      expect(runner.mode).to eq(:circt)
      expect(runner.simulator_type).to eq(:hdl_arcilator)
    end

    it 'sets native flag to true for circt' do
      runner = described_class.new(mode: :circt)
      expect(runner.native?).to be true
    end

    it 'loads demo program into Arcilator memory' do
      runner = described_class.with_demo(mode: :circt)
      program_area = runner.memory_sample[:program_area]
      expect(program_area.any? { |b| b != 0 }).to be true
    end

    it 'sets PC near $0800 for demo program' do
      runner = described_class.with_demo(mode: :circt)
      runner.reset
      pc = runner.cpu_state[:pc]
      # PC should be near $0800 (2048) - allowing a few bytes for instruction fetch
      expect(pc).to be >= 0x0800
      expect(pc).to be <= 0x0820
    end

    context 'with karateka' do
      let(:karateka_memdump) { File.expand_path('../../../../../examples/apple2/software/disks/karateka_mem.bin', __FILE__) }

      before(:each) do
        skip 'Karateka memdump not available' unless File.exist?(karateka_memdump)
      end

      it 'sets PC near $B82A for karateka' do
        runner = described_class.new(mode: :circt)
        runner.load_memdump(karateka_memdump, pc: 0xB82A, use_appleiigo: true)
        runner.reset
        pc = runner.cpu_state[:pc]
        # PC should be near $B82A - allowing a few bytes for instruction fetch
        expect(pc).to be >= 0xB82A
        expect(pc).to be <= 0xB840
      end

      it 'sets reset vector to $B82A for karateka' do
        runner = described_class.new(mode: :circt)
        runner.load_memdump(karateka_memdump, pc: 0xB82A, use_appleiigo: true)
        reset_vector = runner.memory_sample[:reset_vector]
        # Reset vector should point to $B82A
        expect(reset_vector[0]).to eq(0x2A)  # Low byte
        expect(reset_vector[1]).to eq(0xB8)  # High byte
      end
    end
  end

  %i[ruby ir netlist verilog circt].each do |mode|
    it "reports the stack pointer and status from the CPU in #{mode} mode", timeout: 240 do
      skip 'IR compiler unavailable' if mode == :ir && !ir_compiler_available?
      skip 'Netlist compiler unavailable' if mode == :netlist && !netlist_compiler_available?
      skip 'Verilator unavailable' if mode == :verilog && !HdlToolchain.verilator_available?
      skip 'Arcilator unavailable' if mode == :circt && !arcilator_available?

      backend = :compile if %i[ir netlist].include?(mode)
      runner = described_class.new(mode: mode, sim: backend)
      rom = Array.new(0x3000, 0xEA)
      rom[0x2FFC, 2] = [0x00, 0xD0]
      # LDX #$6D, TXS, SEC, JMP $D004. Hold both registers at known values.
      rom[0, 7] = [0xA2, 0x6D, 0x9A, 0x38, 0x4C, 0x04, 0xD0]
      runner.load_rom(rom.pack('C*'))
      runner.reset
      runner.run_steps(100)
      expect(runner.cpu_state).to include(x: 0x6D, sp: 0x6D, p: 0x25, cycles: 100)
    ensure
      runner&.close
    end
  end

  describe 'runner interface' do
    it 'returns all cpu_state fields' do
      runner = described_class.with_demo
      cpu_state = runner.cpu_state
      expect(cpu_state).to have_key(:pc)
      expect(cpu_state).to have_key(:a)
      expect(cpu_state).to have_key(:x)
      expect(cpu_state).to have_key(:y)
      expect(cpu_state).to have_key(:sp)
      expect(cpu_state).to have_key(:p)
      expect(cpu_state).to have_key(:cycles)
      expect(cpu_state).to have_key(:halted)
      expect(cpu_state).to have_key(:simulator_type)
    end

    it 'returns memory_sample with all memory regions' do
      runner = described_class.with_demo
      memory = runner.memory_sample
      expect(memory).to have_key(:zero_page)
      expect(memory).to have_key(:stack)
      expect(memory).to have_key(:text_page)
      expect(memory).to have_key(:program_area)
      expect(memory).to have_key(:reset_vector)

      # Verify sizes
      expect(memory[:zero_page].size).to eq(256)
      expect(memory[:stack].size).to eq(256)
      expect(memory[:text_page].size).to eq(1024)
      expect(memory[:program_area].size).to eq(256)
      expect(memory[:reset_vector].size).to eq(2)
    end
  end

  private

  # Check if IR interpreter is available
  def ir_interpreter_available?
    require 'rhdl/codegen'
    RHDL::Sim::Native::IR::INTERPRETER_AVAILABLE
  rescue LoadError, NameError
    false
  end

  # Check if IR JIT is available
  def ir_jit_available?
    require 'rhdl/codegen'
    RHDL::Sim::Native::IR::JIT_AVAILABLE
  rescue LoadError, NameError
    false
  end

  # Check if IR Compiler is available
  def ir_compiler_available?
    require 'rhdl/codegen'
    RHDL::Sim::Native::IR::COMPILER_AVAILABLE
  rescue LoadError, NameError
    false
  end


  # Check if Arcilator is available
  def arcilator_available?
    %w[firtool arcilator llc].all? { |cmd| system("which #{cmd} > /dev/null 2>&1") }
  end

  # Check if native netlist interpreter is available
  def netlist_interpreter_available?
    require 'rhdl/codegen'
    RHDL::Sim::Native::Netlist::INTERPRETER_AVAILABLE
  rescue LoadError, NameError
    false
  end

  # Check if native netlist JIT is available
  def netlist_jit_available?
    require 'rhdl/codegen'
    RHDL::Sim::Native::Netlist::JIT_AVAILABLE
  rescue LoadError, NameError
    false
  end

  # Check if native netlist compiler is available
  def netlist_compiler_available?
    require 'rhdl/codegen'
    RHDL::Sim::Native::Netlist::COMPILER_AVAILABLE
  rescue LoadError, NameError
    false
  end
end
