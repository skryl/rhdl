# frozen_string_literal: true

require 'spec_helper'

require_relative '../../../../examples/sparc64/utilities/integration/image_builder'
require_relative '../../../../examples/sparc64/utilities/integration/programs'
require_relative '../../../../examples/sparc64/utilities/integration/toolchain'

RSpec.describe RHDL::Examples::SPARC64::Integration::ProgramImageBuilder do
  let(:cache_root) { Dir.mktmpdir('sparc64_program_image_builder_spec') }
  let(:builder) { described_class.new(cache_root: cache_root) }

  after do
    FileUtils.rm_rf(cache_root)
  end

  it 'defines all named benchmark programs' do
    programs = RHDL::Examples::SPARC64::Integration::Programs.all
    expect(programs.map(&:name)).to eq(%i[prime_sieve mandelbrot game_of_life])
    expect(programs.map(&:expected_value)).to eq([0xA0, 0xFFF0, 0x2])
  end

  it 'raises on unknown benchmark names' do
    expect do
      RHDL::Examples::SPARC64::Integration::Programs.fetch(:missing)
    end.to raise_error(KeyError, /Unknown SPARC64 integration program/)
  end

  it 'rebuilds a dual-core image after a failed copy leaves a partial binary' do
    tools = RHDL::Examples::SPARC64::Integration::Toolchain
    %w[llvm-mc ld.lld llvm-objcopy].each do |tool|
      skip "#{tool} unavailable" unless tools.which(tool)
    end

    program = RHDL::Examples::SPARC64::Integration::Programs.fetch(:dual_core_sum_squares)
    interrupted = false
    allow(builder).to receive(:run!).and_wrap_original do |command, *args|
      if !interrupted && args.include?('binary') && args[-2].end_with?("#{program.name}.elf")
        interrupted = true
        File.binwrite(args.last, 'partial')
        raise 'copy interrupted'
      end
      command.call(*args)
    end
    expect { builder.build(program) }.to raise_error('copy interrupted')
    image = builder.build(program)
    expect(image.program_bytes).to include([2, 3, 5, 7, 11, 13, 17, 19].pack('Q>*'))
  end

  it 'builds separate boot and DRAM images for each benchmark' do
    skip 'llvm-mc not available' unless RHDL::Examples::SPARC64::Integration::Toolchain.which('llvm-mc')
    skip 'ld.lld not available' unless RHDL::Examples::SPARC64::Integration::Toolchain.which('ld.lld')
    skip 'llvm-objcopy not available' unless RHDL::Examples::SPARC64::Integration::Toolchain.which('llvm-objcopy')

    RHDL::Examples::SPARC64::Integration::Programs.all.each do |program|
      result = builder.build(program)
      boot_linker_path = File.join(result.build_dir, 'boot.ld')

      expect(result.boot_bytes.bytesize).to be > 0
      expect(result.program_bytes.bytesize).to be > 0
      expect(File).to exist(result.boot_bin_path)
      expect(File).to exist(result.program_bin_path)
      expect(File).to exist(boot_linker_path)
      expect(File.read(result.boot_source_path).scan(/^  \.word 0x[0-9A-F]{8}$/).size).to eq(4)
      # The physical power-on vector is at +0x20. Its absolute jump and
      # delay slot must reach the same DRAM entry as the low branch table.
      expect(result.boot_bytes.byteslice(0x20, 12).unpack('N*')).to eq(
        [0x0D00_0040, 0x81C1_A000, 0x0100_0000]
      )
      expect(File.read(boot_linker_path)).to include('program_entry = 0x10000;')
      expect(result.boot_bytes.bytesize).to eq(64)
      expect(File.read(result.program_source_path)).to include('MAILBOX_STATUS')
      expect(File.read(result.program_source_path)).to include('.equ PROGRAM_ENTRY_LOCK, 0x1010')
      expect(File.read(result.program_source_path)).to include('ldstub [%g6], %g7')
      expect(File.read(result.program_source_path)).to include('benchmark_parking_loop:')
      expect(File.read(result.program_source_path)).to match(/\.section \.text\n(?:  nop\n){8}/)
    end
  end

  it 'reuses cached build artifacts when source digests match' do
    skip 'llvm-mc not available' unless RHDL::Examples::SPARC64::Integration::Toolchain.which('llvm-mc')
    skip 'ld.lld not available' unless RHDL::Examples::SPARC64::Integration::Toolchain.which('ld.lld')
    skip 'llvm-objcopy not available' unless RHDL::Examples::SPARC64::Integration::Toolchain.which('llvm-objcopy')

    program = RHDL::Examples::SPARC64::Integration::Programs.fetch(:prime_sieve)
    # One target probe serves both source files. A cache hit needs no tools.
    expect(RHDL::Examples::SPARC64::Integration::Toolchain).to receive(:llvm_mc).once.and_call_original
    first = builder.build(program)
    second = builder.build(program)

    expect(second.build_dir).to eq(first.build_dir)
    expect(second.boot_bytes).to eq(first.boot_bytes)
    expect(second.program_bytes).to eq(first.program_bytes)
  end
end
