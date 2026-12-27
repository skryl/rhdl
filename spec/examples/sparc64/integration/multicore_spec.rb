# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../examples/sparc64/utilities/integration/programs'

RSpec.describe 'SPARC64 physical dual-core execution', slow: true, timeout: 3600 do
  include Sparc64IntegrationSupport

  let(:inputs) { [2, 3, 5, 7, 11, 13, 17, 19] }

  before { skip_unless_program_toolchain! }

  def load_dual!(runner)
    program = runner.load_benchmark(:dual_core_sum_squares)
    images = runner.builder.build(program)
    expect(runner.read_memory(0x3_FFFF_C000, 64)).to eq(images.boot_bytes.bytes)
    expect(runner.read_memory(0xFF_F000_0000, 64)).to eq(images.boot_bytes.bytes)
    expect(runner.read_memory(0x1000, 0x80)).to eq(Array.new(0x80, 0))
    expect(runner.wishbone_trace).to be_empty
    expect(runner.cycle_count).to eq(0)
    offset = images.program_bytes.index(inputs.pack('Q>*'))
    expect(offset).not_to be_nil
    [program, Sparc64IntegrationSupport::PROGRAM_BASE + offset]
  end

  def expect_read!(trace, addr, value, after:, before:)
    observed = trace.any? do |event|
      event.op == :read && event.addr == addr && event.sel == 0xff &&
        event.read_data == value && event.cycle > after && event.cycle < before
    end
    expect(observed).to be(true),
      format('Missing read of %d at 0x%X between cycles %d and %d', value, addr, after, before)
  end

  def execute_dual!(runner, corrupt: false, batch: 257)
    program, base = load_dual!(runner)
    data = inputs.dup
    if corrupt
      # Change only the secondary's last operand. Both reductions and the
      # reported value must change, and the guest must reject the checksum.
      data[-1] += 1
      runner.write_memory(base + 7 * 8, [data.last].pack('Q>'))
    end
    partials = data.each_slice(4).map { |slice| slice.sum { |n| n * n } }
    total = partials.sum
    status = corrupt ? 0xFFFF_FFFF_FFFF_FFFF : 1
    result = runner.run_until_complete(max_cycles: program.max_cycles, batch_cycles: batch)
    expect(result.except(:wishbone_trace)).to include(
      completed: true, timeout: false, boot_handoff_seen: true,
      single_entry_claimed: false, secondary_core_parked: false,
      mailbox_value: total, mailbox_status: status, unmapped_accesses: []
    )
    expect(result[:cycles]).to be < program.max_cycles
    trace = runner.wishbone_trace
    expect(trace.size).to be >= program.min_transactions
    expect(trace.any? { |e| e.addr == 0x1010 }).to be(false)
    # Ignore the bridge's power-on clearing of the first four DRAM words.
    writes = trace.select { |e| e.op == :write && e.addr >= 0x20 }
    expect(writes.map(&:addr)).to match_array([0x1040, 0x1048, 0x1050, 0x1060, 0x1068, 0x1070, 0x1008, 0x1000])
    expect(writes.map(&:sel).uniq).to eq([0xff])
    by_addr = writes.to_h { |event| [event.addr, event] }
    [0x1040, 0x1060].each_with_index do |slot, core|
      witness, partial, reduction = by_addr.values_at(slot, slot + 8, slot + 16)
      # Check the live CPU/thread bits and active flag, independent of the
      # rest of ASR26, which includes dynamic scheduler state.
      expect(witness.write_data & 0x3f01).to eq((core << 10) | 1)
      expect(partial.write_data).to eq(partials[core])
      expect(reduction.write_data).to eq(total)
      4.times do |i|
        index = core * 4 + i
        expect_read!(trace, base + index * 8, data[index], after: witness.cycle, before: partial.cycle)
      end
      peer = by_addr.fetch((slot ^ 32) + 8)
      expect_read!(trace, peer.addr, partials[1 - core], after: peer.cycle, before: reduction.cycle)
      expect(reduction.cycle).to be > partial.cycle
      expect(reduction.cycle).to be < by_addr[0x1008].cycle
    end
    expect_read!(trace, 0x1070, total, after: by_addr[0x1070].cycle, before: by_addr[0x1008].cycle)
    expect(by_addr[0x1008].write_data).to eq(total)
    expect(trace.last).to have_attributes(
      op: :write, addr: 0x1000, write_data: status, cycle: result[:cycles] - 1
    )
    trace
  end

  it 'starts fresh on sequential single-core, dual-core and corrupted dual-core images' do
    runner = build_parity_runner(artifact: :staged_verilog_verilator)
    expect_benchmark_trace!(runner, :game_of_life)
    execute_dual!(runner)
    execute_dual!(runner, corrupt: true)
  end

  [0, 1].each do |active_core|
    it "cannot complete with only core #{active_core} running" do
      runner = build_parity_runner(artifact: :staged_verilog_verilator)
      program = RHDL::Examples::SPARC64::Integration::Programs.fetch(:dual_core_sum_squares)
      images = runner.builder.build(program)
      # Park one core with ba,a . in its reset vector. Core 0 executes the
      # high PROM at offset 32. Core 1 starts in the low branch table.
      boot = images.boot_bytes.dup
      boot[active_core * 32, 16] = Array.new(4, 0x3080_0000).pack('N*')
      runner.runner.load_images(boot_image: boot, program_image: images.program_bytes)
      result = runner.run_until_complete(max_cycles: 5_000, batch_cycles: 211)
      expect(result.except(:wishbone_trace)).to include(
        completed: false, timeout: true, cycles: 5_000, boot_handoff_seen: true,
        single_entry_claimed: false, secondary_core_parked: false,
        mailbox_status: 0, mailbox_value: 0, unmapped_accesses: []
      )
      writes = runner.wishbone_trace.select { |e| e.op == :write && e.addr >= 0x20 }
      slot = 0x1040 + 32 * active_core
      expect(writes.map(&:addr)).to eq([slot, slot + 8])
      expect(writes.first.write_data & 0x3f01).to eq((active_core << 10) | 1)
      expect(writes.last.write_data).to eq([87, 940][active_core])
      expect_read!(runner.wishbone_trace, (slot ^ 32) + 8, 0, after: writes.last.cycle, before: result[:cycles])
    end
  end

  %i[
    staged_verilog_arcilator rhdl_mlir_arcilator rhdl_verilog_verilator
    imported_ir_compiler rhdl_ir_compiler
  ].each do |artifact|
    # The Ruby-only path elaborates and compiles the full 490-module design
    # independently of the smaller payload created during HDL import.
    budget = artifact == :rhdl_ir_compiler ? 3 * 3600 : 3600
    it "matches every staged RTL Wishbone acknowledgment on #{artifact}", timeout: budget do
      candidate = build_parity_runner(artifact: artifact)
      baseline = build_parity_runner(artifact: :staged_verilog_verilator)
      actual = execute_dual!(candidate)
      reference = execute_dual!(baseline, batch: 100_000)
      expect(actual.length).to eq(reference.length)
      mismatch = reference.each_index.find { |i| actual[i] != reference[i] }
      expect(actual[mismatch]).to eq(reference[mismatch]) if mismatch

      # Reuse each backend after both strands have run, then elect and
      # park again. This exposes stale completion or privilege state.
      expect_benchmark_trace!(candidate, :game_of_life)
    end
  end
end
