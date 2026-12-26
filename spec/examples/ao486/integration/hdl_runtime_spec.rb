# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/sim/native/abi'
require_relative 'support'

RSpec.describe 'AO486 native HDL runtime', timeout: 420 do
  include Ao486IntegrationSupport

  { circt: :arcilator, verilog: :verilator }.each do |mode, backend|
    it "executes the reset vector and BIOS on #{backend} through the headless ABI" do
      skip 'Arcilator unavailable' if mode == :circt && !HdlToolchain.arcilator_available?
      skip 'Verilator unavailable' if mode == :verilog && !HdlToolchain.verilator_available?

      runner = RHDL::Examples::AO486::HeadlessRunner.new(mode: mode, headless: true)
      runner.load_bios
      runner.run(max_cycles: 2)
      sim = runner.sim
      expect(sim).not_to be_nil
      expect(sim.is_a?(RHDL::Sim::Native::ABI::Simulator)).to be(true)
      expect(sim.runner_supported?).to be(true)
      expect(sim.runner_kind).to eq(:ao486)
      expect(sim.input_names).to include('rst_n', 'clk')
      expect(sim.output_names).to include('trace_wr_eip')
      expect(sim.peek('pipeline_inst__decode_inst__eip')).to eq(0xFFF0)
      expect(sim.runner_read_memory(0xFFFF0, 1, mapped: true)).to eq([0xEA])
      expect(sim.trace_supported?).to be(true)

      sim.trace_all_signals
      sim.trace_start
      sequence = []
      500.times do
        sim.runner_run_cycles(1)
        sim.trace_capture
        sequence << sim.peek_by_idx(sim.get_signal_idx('trace_wr_eip'))
        break if sequence.last == 0xE0A3
      end
      sim.trace_stop
      expect(sequence).to include(0xE05B, 0xE06B, 0xE071, 0xE0A3)
      expect(sim.peek('exception_inst__exc_vector')).to eq(0)
      expect(sim.trace_change_count).to be_positive
      expect(sim.trace_to_vcd).to include('$timescale', 'trace_wr_eip', '#')
    ensure
      sim&.close if sim&.respond_to?(:close)
    end
  end

  def boot_runner(backend)
    skip 'Arcilator unavailable' if backend == :arcilator && !HdlToolchain.arcilator_available?
    skip 'Verilator unavailable' if backend == :verilator && !HdlToolchain.verilator_available?
    skip 'IR compiler unavailable' if backend == :ir && !RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    ao486_runner_classes.fetch(backend).new(headless: true).tap do |runner|
      runner.load_bios
      runner.load_dos
    end
  end

  %i[ir arcilator verilator].each do |backend|
    it "delivers translated keyboard input once without a duplicate IRQ on #{backend}" do
      runner = boot_runner(backend)
      runner.run(cycles: 12_000)
      runner.send_keys('V')
      state = runner.run(cycles: 1)
      expect(state[:keyboard_buffer_size]).to eq(0)
      expect(runner.sim.peek('interrupt_do')).to eq(0)
      expect(runner.sim.runner_ao486_last_irq_vector).to be_nil
      runner.run(cycles: 64)
      expect(runner.sim.peek('exception_inst__exc_vector')).not_to eq(0)
    ensure
      runner&.close
    end

    it "holds the timer interrupt vector through the CPU sampling edge on #{backend}" do
      runner = boot_runner(backend)
      # At this boundary dec_eip already points at the POST handoff,
      # while the registered decoder EIP will reach it on the next edge.
      runner.run(cycles: 1_000)
      sim = runner.sim
      expect(sim.peek('pipeline_inst__decode_inst__eip')).to eq(sim.peek('trace_arch_eip'))

      # The first timer period starts at the handoff. One cycle early
      # changes which instruction is interrupted during a FreeDOS boot.
      sim.runner_run_cycles(65_536)
      expect(sim.peek('interrupt_do')).to eq(0)
      sim.runner_run_cycles(1)
      expect(sim.peek('interrupt_do')).to eq(1)
      expect(sim.peek('interrupt_vector')).to eq(8)
      done = sim.get_signal_idx('interrupt_done')
      10_000.times do
        sim.runner_run_cycles(1)
        break if sim.peek_by_idx(done) == 1
      end

      # exception.v registers interrupt_done, then samples the vector on
      # the following rising edge. A premature clear dispatches vector zero.
      expect(sim.peek('interrupt_done')).to eq(1)
      expect(sim.peek('interrupt_vector')).to eq(8)
      sim.runner_run_cycles(1)
      expect(sim.peek('exception_inst__exc_vector')).to eq(8)

      sim.runner_run_cycles(10_000)
      expect(sim.runner_read_memory(0x046C, 4, mapped: false)).to eq([1, 0, 0, 0])
    ensure
      runner&.close
    end
  end

  it 'leaves guest interrupt handlers and loader data alone after POST' do
    skip 'Arcilator unavailable' unless HdlToolchain.arcilator_available?

    runner = RHDL::Examples::AO486::ArcilatorRunner.new(headless: true)
    runner.load_bios
    runner.load_dos
    runner.run(cycles: 1_500)
    sim = runner.sim

    # Reproduce the loader hooking INT 12h. The four bytes preceding its
    # handler belong to the guest, even when it chains to a different BIOS.
    vector = [0x03CD, 0x0070].pack('v2').bytes
    chain = [0x2000, 0xF000].pack('v2').bytes
    sim.runner_write_memory(0x12 * 4, vector, mapped: false)
    sim.runner_write_memory(0x0AC9, chain, mapped: false)
    sim.runner_run_cycles(1)
    expect(sim.runner_read_memory(0x0AC9, 4, mapped: false)).to eq(chain)
  ensure
    runner&.close
  end

  { arcilator: 1_800, ir: 7_200 }.each do |backend, timeout|
    it "boots DOS and processes keyboard input on #{backend}", slow: true, timeout: timeout do
      skip 'Arcilator unavailable' if backend == :arcilator && !HdlToolchain.arcilator_available?
      skip 'IR compiler unavailable' if backend == :ir && !RHDL::Sim::Native::IR::COMPILER_AVAILABLE

      options = { headless: true }
      options[:backend] = :compiler if backend == :ir
      runner = ao486_runner_classes.fetch(backend).new(**options)
      runner.load_bios
      runner.load_dos(path: dos622_disk_path)
      state = boot_dos622(runner)
      expect(state[:shell_prompt_detected]).to be(true), runner.render_display
      expect(runner.render_display).to include('Booting MS-DOS 6.22')
      expect(runner.read_bytes(0x2A * 4, 4, mapped: false)).to eq([0xD2, 0x40, 0x0F, 0x00])

      runner.send_keys("VER\r")
      runner.run(cycles: 1_000_000)
      display = runner.render_display
      expect(display).to include('A:\\>VER', 'MS-DOS Version 6.22')
      expect(display).not_to include('Divide overflow')
    ensure
      runner&.close if runner.respond_to?(:close)
    end
  end
end
