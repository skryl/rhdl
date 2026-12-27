# frozen_string_literal: true

require 'spec_helper'

require_relative '../../../../examples/sparc64/utilities/integration/image_builder'
require_relative '../../../../examples/sparc64/utilities/integration/programs'
require_relative '../../../../examples/sparc64/utilities/integration/toolchain'
require_relative '../../../../examples/sparc64/utilities/runners/verilator_runner'

RSpec.describe RHDL::Examples::SPARC64::VerilatorRunner, :slow, timeout: 3600 do
  let(:image_cache_root) { Dir.mktmpdir('sparc64_verilator_smoke_images') }

  after { FileUtils.rm_rf(image_cache_root) }

  it 'builds the concrete Verilator harness, hands off to DRAM, and reaches mailbox completion' do
    %w[verilator llvm-mc ld.lld llvm-objcopy].each do |tool|
      skip "#{tool} not available" unless RHDL::Examples::SPARC64::Integration::Toolchain.which(tool)
    end

    program = RHDL::Examples::SPARC64::Integration::Programs::Program.new(
      name: :verilator_smoke,
      description: 'Minimal mailbox smoke program for the Verilator runner.',
      expected_value: 0x55AA,
      max_cycles: 1_500,
      min_transactions: 1,
      program_source: <<~ASM
        .section .text
        .global _start
      _start:
        sethi %hi(MAILBOX_VALUE), %g3
        or %g3, %lo(MAILBOX_VALUE), %g3
        sethi %hi(0x55AA), %g2
        or %g2, %lo(0x55AA), %g2
        stx %g2, [%g3]
        sethi %hi(MAILBOX_STATUS), %g3
        or %g3, %lo(MAILBOX_STATUS), %g3
        mov 1, %g2
        stx %g2, [%g3]
      spin:
        ba,a spin
        nop
      ASM
    )

    images = RHDL::Examples::SPARC64::Integration::ProgramImageBuilder.new(
      cache_root: image_cache_root
    ).build(program)

    # Build on a cold cache and reuse the same staged RTL as parity tests.
    # The firmware and simulator instance remain private to this example.
    runner = described_class.new(fast_boot: true)

    runner.load_images(
      boot_image: images.boot_bytes,
      program_image: images.program_bytes
    )

    expect(runner.read_memory(0, images.boot_bytes.bytesize)).to eq(images.boot_bytes.bytes)
    expect(runner.read_memory(0xFF_F000_0000, images.boot_bytes.bytesize)).to eq(images.boot_bytes.bytes)
    expect(
      runner.read_memory(
        RHDL::Examples::SPARC64::Integration::FLASH_BOOT_BASE,
        images.boot_bytes.bytesize
      )
    ).to eq(images.boot_bytes.bytes)
    expect(
      runner.read_memory(
        RHDL::Examples::SPARC64::Integration::BOOT_PROM_ALIAS_BASE,
        images.boot_bytes.bytesize
      )
    ).to eq(images.boot_bytes.bytes)
    expect(
      runner.read_memory(
        RHDL::Examples::SPARC64::Integration::PROGRAM_BASE,
        images.program_bytes.bytesize
      )
    ).to eq(images.program_bytes.bytes)

    result = runner.run_until_complete(max_cycles: program.max_cycles, batch_cycles: 1_500)
    program_words = images.program_bytes.bytes.each_slice(8).first(2).map do |slice|
      slice.reduce(0) { |acc, byte| (acc << 8) | (byte & 0xFF) }
    end

    expect(result[:completed]).to be(true)
    expect(result[:single_entry_claimed]).to be(true)
    reset_fetches = result[:wishbone_trace].select { |event| event.op == :read && event.addr == 0xFF_F000_0020 }
    expect(reset_fetches.map(&:sel)).to eq([0xf0, 0x0f])
    expect(reset_fetches.map(&:read_data).uniq).to eq([images.boot_bytes.byteslice(0x20, 8).unpack1('Q>')])
    expect(result[:timeout]).to be(false)
    expect(result[:mailbox_status]).to eq(1)
    expect(result[:mailbox_value]).to eq(0x55AA)
    expect(result[:unmapped_accesses]).to be_empty
    expect(result[:wishbone_trace]).not_to be_empty
    expect(result[:cycles]).to be < program.max_cycles
    expect(result[:wishbone_trace].last).to have_attributes(
      cycle: result[:cycles] - 1, op: :write, addr: RHDL::Examples::SPARC64::Integration::MAILBOX_STATUS,
      read_data: nil, write_data: 1
    )
    expect(result[:wishbone_trace].find { |event| event.op == :read }.write_data).to be_nil
    expect(
      result[:wishbone_trace].any? { |event| event.addr >= RHDL::Examples::SPARC64::Integration::PROGRAM_BASE }
    ).to be(true)
    expect(
      result[:wishbone_trace].any? do |event|
        event.addr == RHDL::Examples::SPARC64::Integration::PROGRAM_BASE &&
          event.read_data == program_words[0]
      end
    ).to be(true)
    expect(
      result[:wishbone_trace].any? do |event|
        event.addr == (RHDL::Examples::SPARC64::Integration::PROGRAM_BASE + 8) &&
          event.read_data == program_words[1]
      end
    ).to be(true)
    expect(
      result[:wishbone_trace].any? do |event|
        event.op == :write &&
          event.addr == RHDL::Examples::SPARC64::Integration::MAILBOX_STATUS &&
          event.write_data == 1
      end
    ).to be(true)
    expect(
      result[:wishbone_trace].any? do |event|
        event.op == :write &&
          event.addr == RHDL::Examples::SPARC64::Integration::MAILBOX_VALUE &&
          event.write_data == 0x55AA
      end
    ).to be(true)
  ensure
    runner&.sim&.close
  end
end
