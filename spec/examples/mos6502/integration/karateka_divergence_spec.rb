# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/codegen'
require_relative '../../../../examples/mos6502/utilities/apple2/bus'
require_relative '../../../../examples/mos6502/utilities/simulators/isa_simulator_native'
require_relative '../../../../examples/mos6502/utilities/runners/ir_runner'
require_relative '../../../../examples/mos6502/utilities/runners/headless_runner'

RSpec.describe 'Karateka MOS6502 4-Way Divergence Analysis' do
  before do
    skip 'Native ISA simulator not available' unless RHDL::Examples::MOS6502::NATIVE_AVAILABLE

    software = File.expand_path('../../../../examples/mos6502/software', __dir__)
    @rom_data = File.binread(File.join(software, 'roms/appleiigo.rom')).bytes
    @karateka_mem = File.binread(File.join(software, 'disks/karateka_mem.bin')).bytes
  end

  def ir_backend_available?(backend)
    simulator = RHDL::Sim::Native::IR::Simulator
    simulator::BACKEND_CONFIGS.fetch(simulator.normalize_backend_name(backend))[:available]
  end

  def create_karateka_rom
    rom = @rom_data.dup
    rom[0x2FFC] = 0x2A  # low byte of $B82A
    rom[0x2FFD] = 0xB8  # high byte of $B82A
    rom
  end

  def create_isa_simulator
    karateka_rom = create_karateka_rom
    bus = RHDL::Examples::MOS6502::Apple2Bus.new
    bus.load_rom(karateka_rom, base_addr: 0xD000)
    bus.load_ram(@karateka_mem, base_addr: 0x0000)

    cpu = RHDL::Examples::MOS6502::ISASimulatorNative.new(bus)
    cpu.load_bytes(@karateka_mem, 0x0000)
    cpu.load_bytes(karateka_rom, 0xD000)

    bus.read(0xC050)  # TXTCLR
    bus.read(0xC052)  # MIXCLR
    bus.read(0xC054)  # PAGE1
    bus.read(0xC057)  # HIRES
    cpu.set_video_state(false, false, false, true)
    cpu.reset

    cpu
  end

  def create_ir_simulator(backend)
    runner = RHDL::Examples::MOS6502::IrRunner.new(backend)
    karateka_rom = create_karateka_rom

    runner.load_rom(karateka_rom, base_addr: 0xD000)
    runner.load_ram(@karateka_mem, base_addr: 0x0000)
    runner.set_reset_vector(0xB82A)
    runner.reset

    runner
  end

  def create_verilator_simulator
    runner = RHDL::Examples::MOS6502::HeadlessRunner.new(mode: :verilog).runner
    karateka_rom = create_karateka_rom

    runner.load_memory(karateka_rom, 0xD000)
    runner.load_memory(@karateka_mem, 0x0000)
    runner.set_reset_vector(0xB82A)
    runner.reset

    runner
  end

  def opcode_trace(runner, count)
    if runner.respond_to?(:run_instructions_with_opcodes)
      runner.run_instructions_with_opcodes(count)
    else
      runner.sim.runner_run_instructions_with_opcodes(count)
    end
  end

  def isa_opcode(cpu)
    pc = cpu.pc
    [pc, cpu.peek(pc), cpu.sp]
  end

  # HDL fetch and decode take extra clock ticks. Compare the machines at
  # instruction boundaries, when the previous instruction has retired and
  # the next opcode has just entered DECODE. Its address is now reg_pc - 1.
  def compare_karateka(backend, target_cycles:, trace_instructions:, batch_size: 20_000)
    cpu = create_isa_simulator
    runner = backend == :verilator ? create_verilator_simulator : create_ir_simulator(backend)
    sim = runner.sim
    expect(opcode_trace(runner, 1)).to eq([isa_opcode(cpu)])

    instructions = 0
    checkpoints = []
    initial_screen = sim.runner_read_memory(0x2000, 0x4000)
    screen_changed = false
    while cpu.cycles < target_cycles || instructions < trace_instructions
      trace = opcode_trace(runner, batch_size)
      expect(trace.size).to eq(batch_size)
      if instructions < trace_instructions
        trace.each_with_index do |actual, index|
          cpu.step
          expected = isa_opcode(cpu)
          next if expected == actual

          expect(actual).to eq(expected), "#{backend} diverged at instruction #{instructions + index + 1}: #{actual} vs #{expected}"
        end
      else
        expect(cpu.run(batch_size)).to eq(batch_size)
      end
      instructions += batch_size
      expect(trace.last).to eq(isa_opcode(cpu))
      expect(sim.peek('halted')).to eq(0)
      expect([sim.peek('reg_a'), sim.peek('reg_x'), sim.peek('reg_y')]).to eq([cpu.a, cpu.x, cpu.y])

      # Read the active native memories. The Ruby bus copies contain the
      # initial image and are not updated by batched instruction execution.
      [[0x0400, 0x400], [0x2000, 0x4000]].each do |address, size|
        bytes = sim.runner_read_memory(address, size, mapped: false)
        expected = Array.new(size) { |i| cpu.peek(address + i) }
        expect(bytes.size).to eq(size)
        if bytes != expected
          offset = bytes.each_index.find { |i| bytes[i] != expected[i] }
          expect(bytes[offset]).to eq(expected[offset]),
            "#{backend} screen mismatch at $#{(address + offset).to_s(16)} after #{instructions} instructions"
        end
        screen_changed = true if address == 0x2000 && bytes != initial_screen
      end
      checkpoints << cpu.cycles
    end
    [2_000_000, 5_000_000, target_cycles].uniq.each do |milestone|
      next if milestone > target_cycles

      expect(checkpoints.count { |cycles| cycles <= milestone }).to be >= milestone / 100_000
    end
    expect(screen_changed).to be(true) if target_cycles >= 10_000_000
  ensure
    cpu&.close
    sim&.close if sim.respond_to?(:close)
  end

  # A single continuous run includes the original 2M, 5M and 20M cycle
  # checkpoints as well as the first million instruction comparisons.
  [:compile, :verilator].each do |backend|
    it "matches ISA opcodes for 1M instructions and both HiRes pages through 20M cycles (#{backend})", timeout: 360 do
      available = backend == :verilator ? HdlToolchain.verilator_available? : ir_backend_available?(backend)
      skip "#{backend} not available" unless available

      compare_karateka(backend, target_cycles: 20_000_000, trace_instructions: 1_000_000)
    end
  end

  # The native JIT currently evaluates the CIRCT expression trees at runtime.
  # Run repeated opcode batches here and the complete trace in the slow suite.
  it 'matches the JIT against ISA across 4,000 instructions', timeout: 120 do
    skip 'JIT not available' unless ir_backend_available?(:jit)

    compare_karateka(:jit, target_cycles: 0, trace_instructions: 4_000, batch_size: 500)
  end

  it 'matches interpreter instruction batches against ISA', timeout: 60 do
    skip 'Interpreter not available' unless ir_backend_available?(:interpret)

    compare_karateka(:interpret, target_cycles: 0, trace_instructions: 200, batch_size: 100)
  end

  it 'returns to the ISA address and stack pointer after RTS in the JIT', timeout: 60 do
    skip 'JIT not available' unless ir_backend_available?(:jit)

    runner = create_ir_simulator(:jit)
    trace = opcode_trace(runner, 100)
    rts = trace.index { |_, op, _| op == 0x60 }
    expect(rts).not_to be_nil
    cpu = create_isa_simulator
    cpu.run(rts + 1)
    expect(trace.fetch(rts + 1)).to eq(isa_opcode(cpu))
    expect(trace.fetch(rts + 1).last).to eq((trace.fetch(rts).last + 2) & 0xff)
  ensure
    cpu&.close
    runner&.sim&.close
  end

  { interpret: 5_000_000, jit: 20_000_000, compile: 10_000_000 }.each do |backend, cycles|
    # At ~2k HDL ticks per second, the full runtime-evaluated JIT trace
    # (about 28M ticks) takes several hours even on an idle machine.
    timeout = backend == :compile ? 600 : 32_400
    it "matches #{backend} against ISA through #{cycles} cycles", :slow, timeout: timeout do
      skip "#{backend} not available" unless ir_backend_available?(backend)

      compare_karateka(backend, target_cycles: cycles, trace_instructions: 1_000_000)
    end
  end

  it 'benchmarks ISA, JIT, Compile, Verilator (20M cycles)', :slow, :benchmark, timeout: 32_400 do
    skip 'JIT not available' unless ir_backend_available?(:jit)
    skip 'Compiler not available' unless ir_backend_available?(:compile)

    cycles = 20_000_000
    cpu = create_isa_simulator
    runners = { ISA: cpu, JIT: create_ir_simulator(:jit), Compile: create_ir_simulator(:compile) }
    runners[:Verilator] = create_verilator_simulator if HdlToolchain.verilator_available?

    rates = {}
    runners.each do |name, runner|
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if runner == cpu
        runner.run_cycles(cycles)
        actual_cycles = runner.cycles
      else
        runner.run_steps(cycles)
        actual_cycles = runner.cycle_count
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
      expect(actual_cycles).to be >= cycles
      rates[name] = actual_cycles / elapsed / 1_000_000
      puts format('%-10s %d cycles in %.2fs, %.3f MHz (%.3fx ISA)',
                  name, actual_cycles, elapsed, rates[name], rates[name] / rates[:ISA])
    end
    expect(rates.size).to be >= 3
  ensure
    cpu&.close
  end
end
