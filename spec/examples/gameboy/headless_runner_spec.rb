# frozen_string_literal: true

require 'spec_helper'

# Add the utilities path to load the headless runner
$LOAD_PATH.unshift(File.expand_path('../../../../examples/gameboy/utilities/runners', __FILE__))
require 'headless_runner'

RSpec.describe RHDL::Examples::GameBoy::HeadlessRunner, :slow do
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

    it 'loads test ROM' do
      runner = described_class.with_test_rom
      expect(runner.rom_size).to be > 0
    end

    it 'can reset the system' do
      runner = described_class.with_test_rom
      expect { runner.reset }.not_to raise_error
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

    it 'loads test ROM into IR simulator' do
      runner = described_class.with_test_rom(mode: :ir, sim: :interpret)
      expect(runner.rom_size).to be > 0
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

    it 'loads test ROM into IR simulator' do
      runner = described_class.with_test_rom(mode: :ir, sim: :jit)
      expect(runner.rom_size).to be > 0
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

    it 'loads test ROM into IR simulator' do
      runner = described_class.with_test_rom(mode: :ir, sim: :compile)
      expect(runner.rom_size).to be > 0
    end
  end

  describe 'Verilog mode' do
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

    it 'loads test ROM into Verilator' do
      runner = described_class.with_test_rom(mode: :verilog)
      expect(runner.rom_size).to be > 0
    end

    it 'exposes the native sim object uniformly' do
      require_relative '../../../examples/gameboy/utilities/runners/verilator_runner'
      fake_sim = instance_double('Sim')
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::VerilogRunner',
        native?: true,
        simulator_type: :hdl_verilator,
        sim: fake_sim
      )
      allow(RHDL::Examples::GameBoy::VerilogRunner).to receive(:new).and_return(fake_runner)

      runner = described_class.new(mode: :verilog)
      expect(runner.sim).to eq(fake_sim)
    end

    it 'passes direct verilog and staged-verilog options to VerilogRunner' do
      require_relative '../../../examples/gameboy/utilities/runners/verilator_runner'
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::VerilogRunner',
        native?: true,
        simulator_type: :hdl_verilator
      )
      allow(RHDL::Examples::GameBoy::VerilogRunner).to receive(:new).and_return(fake_runner)

      runner = described_class.new(
        mode: :verilog,
        verilog_dir: '/tmp/gameboy_import',
        top: 'Gameboy',
        use_staged_verilog: true
      )

      expect(RHDL::Examples::GameBoy::VerilogRunner).to have_received(:new).with(
        hdl_dir: nil,
        verilog_dir: '/tmp/gameboy_import',
        top: 'Gameboy',
        use_staged_verilog: true,
        use_normalized_verilog: false,
        use_rhdl_source: false,
        threads: 1
      )
      expect(runner.verilog_dir).to eq('/tmp/gameboy_import')
      expect(runner.top).to eq('Gameboy')
      expect(runner.use_staged_verilog).to eq(true)
    end
  end

  describe 'CIRCT mode' do
    it 'passes imported HDL options to ArcilatorRunner' do
      require_relative '../../../examples/gameboy/utilities/runners/arcilator_runner'
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::ArcilatorRunner',
        native?: true,
        simulator_type: :hdl_arcilator
      )
      allow(RHDL::Examples::GameBoy::ArcilatorRunner).to receive(:new).and_return(fake_runner)

      runner = described_class.new(
        mode: :circt,
        hdl_dir: '/tmp/gameboy_import',
        top: 'Gameboy'
      )

      expect(RHDL::Examples::GameBoy::ArcilatorRunner).to have_received(:new).with(
        hdl_dir: '/tmp/gameboy_import',
        top: 'Gameboy',
        use_staged_verilog: true,
        use_normalized_verilog: false,
        use_rhdl_source: false,
        jit: false
      )
      expect(runner.mode).to eq(:circt)
      expect(runner.backend).to eq(:compile)
      expect(runner.simulator_type).to eq(:hdl_arcilator)
    end

    it 'accepts :arcilator as an alias for :circt' do
      require_relative '../../../examples/gameboy/utilities/runners/arcilator_runner'
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::ArcilatorRunner',
        native?: true,
        simulator_type: :hdl_arcilator
      )
      allow(RHDL::Examples::GameBoy::ArcilatorRunner).to receive(:new).and_return(fake_runner)

      runner = described_class.new(mode: :arcilator)

      expect(RHDL::Examples::GameBoy::ArcilatorRunner).to have_received(:new).with(
        hdl_dir: nil,
        top: nil,
        use_staged_verilog: true,
        use_normalized_verilog: false,
        use_rhdl_source: false,
        jit: false
      )
      expect(runner.mode).to eq(:arcilator)
      expect(runner.backend).to eq(:compile)
      expect(runner.simulator_type).to eq(:hdl_arcilator)
    end

    it 'uses --sim style jit backend selection for ArcilatorRunner' do
      require_relative '../../../examples/gameboy/utilities/runners/arcilator_runner'
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::ArcilatorRunner',
        native?: true,
        simulator_type: :hdl_arcilator
      )
      allow(RHDL::Examples::GameBoy::ArcilatorRunner).to receive(:new).and_return(fake_runner)

      runner = described_class.new(mode: :circt, sim: :jit)

      expect(RHDL::Examples::GameBoy::ArcilatorRunner).to have_received(:new).with(
        hdl_dir: nil,
        top: nil,
        use_staged_verilog: true,
        use_normalized_verilog: false,
        use_rhdl_source: false,
        jit: true
      )
      expect(runner.backend).to eq(:jit)
    end

    it 'exposes the native sim object uniformly' do
      require_relative '../../../examples/gameboy/utilities/runners/arcilator_runner'
      fake_sim = instance_double('Sim')
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::ArcilatorRunner',
        native?: true,
        simulator_type: :hdl_arcilator,
        sim: fake_sim
      )
      allow(RHDL::Examples::GameBoy::ArcilatorRunner).to receive(:new).and_return(fake_runner)

      runner = described_class.new(mode: :circt)
      expect(runner.sim).to eq(fake_sim)
    end

    it 'forwards the normalized imported-source selection to ArcilatorRunner' do
      require_relative '../../../examples/gameboy/utilities/runners/arcilator_runner'
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::ArcilatorRunner',
        native?: true,
        simulator_type: :hdl_arcilator
      )
      allow(RHDL::Examples::GameBoy::ArcilatorRunner).to receive(:new).and_return(fake_runner)

      described_class.new(mode: :circt, use_staged_verilog: false, use_normalized_verilog: true)

      expect(RHDL::Examples::GameBoy::ArcilatorRunner).to have_received(:new).with(
        hdl_dir: nil,
        top: nil,
        use_staged_verilog: false,
        use_normalized_verilog: true,
        use_rhdl_source: false,
        jit: false
      )
    end

    it 'forwards the rhdl source selection to ArcilatorRunner' do
      require_relative '../../../examples/gameboy/utilities/runners/arcilator_runner'
      fake_runner = instance_double(
        'RHDL::Examples::GameBoy::ArcilatorRunner',
        native?: true,
        simulator_type: :hdl_arcilator
      )
      allow(RHDL::Examples::GameBoy::ArcilatorRunner).to receive(:new).and_return(fake_runner)

      described_class.new(mode: :circt, use_rhdl_source: true)

      expect(RHDL::Examples::GameBoy::ArcilatorRunner).to have_received(:new).with(
        hdl_dir: nil,
        top: nil,
        use_staged_verilog: false,
        use_normalized_verilog: false,
        use_rhdl_source: true,
        jit: false
      )
    end
  end

  describe 'runner interface' do
    it 'returns all cpu_state fields' do
      runner = described_class.with_test_rom
      cpu_state = runner.cpu_state
      expect(cpu_state).to have_key(:pc)
      expect(cpu_state).to have_key(:a)
      expect(cpu_state).to have_key(:f)
      expect(cpu_state).to have_key(:sp)
      expect(cpu_state).to have_key(:cycles)
      expect(cpu_state).to have_key(:halted)
      expect(cpu_state).to have_key(:simulator_type)
    end

    it 'provides cycle_count method' do
      runner = described_class.with_test_rom
      expect(runner.cycle_count).to be_a(Integer)
      expect(runner.cycle_count).to eq(0)
    end

    it 'provides halted? method' do
      runner = described_class.with_test_rom
      expect([true, false]).to include(runner.halted?)
    end

    it 'provides run_steps method' do
      runner = described_class.with_test_rom
      runner.reset
      expect { runner.run_steps(10) }.not_to raise_error
    end
  end

  describe 'test ROM generation' do
    it 'creates a valid test ROM' do
      rom = described_class.create_test_rom
      expect(rom.size).to be >= 0x150
      # Entry point should be NOP + JP
      expect(rom[0x100]).to eq(0x00)  # NOP
      expect(rom[0x101]).to eq(0xC3)  # JP
    end

    it 'includes Nintendo logo' do
      rom = described_class.create_test_rom
      # First byte of Nintendo logo
      expect(rom[0x104]).to eq(0xCE)
    end

    it 'includes valid header checksum' do
      rom = described_class.create_test_rom
      checksum = 0
      (0x134..0x14C).each { |i| checksum = (checksum - rom[i] - 1) & 0xFF }
      expect(rom[0x14D]).to eq(checksum)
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

end
