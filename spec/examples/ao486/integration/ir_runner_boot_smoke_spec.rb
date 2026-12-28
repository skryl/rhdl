# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/sim/session'
require_relative '../../../support/ao486/parity_package'
require_relative '../../../../examples/ao486/utilities/runners/ir_runner'

RSpec.describe RHDL::Examples::AO486::IrRunner, timeout: 240 do
  # The real L1 cache sweeps its tags on reset. Follow the instructions across
  # refills instead of assuming a particular cycle for the BIOS handoff.
  def trace_until(runner, target, limit:)
    trace = []
    limit.times do
      runner.run(cycles: 1)
      trace << runner.peek('trace_wr_eip')
      break if target === trace.last
    end
    expect(trace.last).to match(target)
    trace
  end

  # These payloads target the FreeDOS loader at 1FE0:7C5E. Its REP MOVSW
  # overwrites the relocated copy, so wait for the far jump before patching it.
  def enter_relocated_loader(runner)
    runner.load_dos(path: freedos_path)
    trace_until(runner, 0x7C5E, limit: 6_000)
  end

  let(:freedos_path) { File.join(described_class::BIN_ROOT, 'fdboot.img') }

  it 'regenerates the native CPU payload from the raised hierarchy' do
    input = <<~MLIR
      hw.module @ao486(in %a: i8, in %b: i8, out y: i1) {
        %zero = hw.constant 0 : i8
        %copy = comb.or %a, %zero : i8
        %source_only_name = comb.icmp bin sge %copy, %b : i8
        hw.output %source_only_name : i1
      }
    MLIR
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cpu.mlir')
      File.write(path, input)
      result = double(normalized_core_mlir_path: path)
      allow(RHDL::Examples::AO486::RuntimeDesign).to receive(:import).and_return(result)
      allow(described_class).to receive(:runtime_cache).and_return({})

      raised = RHDL::Codegen.raise_circt_components(input, namespace: Module.new, strict: true)
      component = raised.components.fetch('ao486')
      expected = component.to_mlir_hierarchy(top_name: 'ao486', fresh: true)
      expect(expected).not_to include('source_only_name')
      expect(expected).to include('hw.constant')
      expect(RHDL::Sim::Native::IR).not_to receive(:sim_json)
      bundle = described_class.runtime_bundle(backend: :compile)
      model = bundle.fetch(:model)
      expect(model.manifest.fetch('mlir_sha256')).to eq(Digest::SHA256.hexdigest(expected))
      expect(model.manifest.fetch('options')).to include('optimize' => true)
      expect(RHDL::Sim::Native::IR::Plan.load(File.binread(model.path)).model_id).to eq(model.model_id)
      optimized = RHDL::Sim::Backends::Rust.optimize(expected)
      expect(optimized).to include('hw.module @ao486', 'comb.icmp')
      expect(optimized).not_to include('hw.constant')
    end
  end

  it 'reports a failed CPU optimization instead of using a different artifact' do
    expect { RHDL::Sim::Backends::Rust.optimize('invalid operation') }
      .to raise_error(ArgumentError, /circt-opt.*error/m)
  end

  it 'rejects unsupported operations before running a raised AO486 design' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cpu.mlir')
      File.write(path, <<~MLIR)
        hw.module @ao486(in %a: i1, out y: i1) {
          sv.verbatim "wire custom = 1'b1;"
          hw.output %a : i1
        }
      MLIR
      result = double(normalized_core_mlir_path: path)
      allow(RHDL::Examples::AO486::RuntimeDesign).to receive(:import).and_return(result)
      allow(described_class).to receive(:runtime_cache).and_return({})

      expect { described_class.runtime_bundle(backend: :compile) }.to raise_error(/sv.verbatim/)
    end
  end

  it 'builds imported parity runtimes from cleaned MLIR via the MLIR frontend', timeout: 360 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.build_from_cleaned_mlir(
      AO486SpecSupport::ParityPackage.mlir,
      backend: :compile
    )
    sim = runner.send(:build_imported_parity_simulator!)

    expect(sim.input_format).to eq(:plan)
    expect(sim.effective_input_format).to eq(:plan)
  ensure
    sim&.close
  end

  it 'reaches the BIOS reset-vector fetch state with the compiler-backed runner' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    state = runner.run(cycles: 2)

    expect(state[:bios_loaded]).to be(true)
    expect(state[:simulator_type]).to eq(:ao486_ir_compile)
    expect(runner.sim.input_format).to eq(:plan)
    expect(runner.sim.effective_input_format).to eq(:plan)
    expect(runner.peek('rst_n')).to eq(1)
    expect(runner.peek('pipeline_inst__decode_inst__eip')).to eq(0xFFF0)
    expect(runner.peek('memory_inst__prefetch_inst__prefetch_address')).to eq(0xFFFF0)
    expect(runner.peek('memory_inst__prefetch_inst__prefetch_length')).to eq(16)
  end

  it 'advances beyond the reset vector into BIOS code with the compiler-backed runner' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    trace_until(runner, 0xE05B, limit: 300)

    expect(runner.peek('pipeline_inst__decode_inst__eip')).to be >= 0xE05B
    expect(runner.peek('trace_wr_eip')).to be >= 0xE05B
  end

  it 'drains the early BIOS prefetch queue and branches past the CMOS shutdown read' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    retired_eips = trace_until(runner, 0xE0A3, limit: 500)

    expect(retired_eips).to include(0xE06B)
    expect(retired_eips).to include(0xE071)
    expect(runner.peek('trace_wr_eip')).to be >= 0xE0A3
    expect(runner.peek('exception_inst__exc_vector')).to eq(0)
    expect(runner.peek('memory_inst__prefetch_control_inst__prefetchfifo_used')).to eq(0)
  end

  it 'seeds the IVT and skips the ROM helper before continuing POST setup' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    retired_eips = trace_until(runner, 0xE0CC, limit: 1_500)

    expect(runner.read_bytes(0x0000, 4, mapped: true)).to eq([0x53, 0xFF, 0x00, 0xF0])
    expect(runner.read_bytes(0x0020, 4, mapped: false)).to eq([0xA5, 0xFE, 0x00, 0xF0])
    expect(runner.read_bytes(0x0040, 4, mapped: false)).to eq([0x65, 0xF0, 0x00, 0xF0])
    expect(runner.read_bytes(0x004C, 4, mapped: false)).to eq([0xFE, 0xE3, 0x00, 0xF0])
    expect(runner.read_bytes(0x0054, 4, mapped: false)).to eq([0x59, 0xF8, 0x00, 0xF0])
    expect(runner.read_bytes(0x00A8, 4, mapped: false)).to eq([0x53, 0xFF, 0x00, 0xF0])
    expect(runner.read_bytes(0x00BC, 4, mapped: false)).to eq([0x53, 0xFF, 0x00, 0xF0])
    expect(runner.read_bytes(0x0058, 4, mapped: false)).to eq([0x2E, 0xE8, 0x00, 0xF0])
    expect(runner.read_bytes(0x005C, 4, mapped: false)).to eq([0xD2, 0xEF, 0x00, 0xF0])
    expect(runner.read_bytes(0x0060, 4, mapped: false)).to eq([0x66, 0x86, 0x00, 0xF0])
    expect(runner.read_bytes(0x0068, 4, mapped: false)).to eq([0x6E, 0xFE, 0x00, 0xF0])
    expect(runner.read_bytes(0x0074, 4, mapped: false)).to eq([0x00, 0x00, 0x00, 0x00])
    expect(runner.read_bytes(0x0180, 4, mapped: false)).to eq([0x00, 0x00, 0x00, 0x00])
    expect(runner.read_bytes(0x01E0, 4, mapped: false)).to eq([0x00, 0x00, 0x00, 0x00])
    expect(retired_eips.any? { |eip| (0x8BF3..0x8C9C).cover?(eip) }).to be(false)
    expect(runner.peek('pipeline_inst__decode_inst__cs_cache')).to eq(0x930F0000FFFF)
  end

  it 'mirrors the DOS boot sector into both the legacy and relocated boot windows' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos

    expected_boot_sector = File.binread(runner.dos_path, 512).bytes
    expect(runner.read_bytes(described_class::DOS_BOOT_SECTOR_ADDR, 16, mapped: false)).to eq(expected_boot_sector.first(16))
    expect(runner.read_bytes(described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR, 16, mapped: false)).to eq(expected_boot_sector.first(16))
    expect(runner.read_bytes(described_class::DOS_BOOT_SECTOR_ADDR + 0x1FE, 2, mapped: false)).to eq([0x55, 0xAA])
    expect(runner.read_bytes(described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x1FE, 2, mapped: false)).to eq([0x55, 0xAA])
  end

  it 'seeds DOS INT 10h and INT 13h stubs outside the bootloader disk buffer window' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos

    expect(runner.read_bytes(described_class::BOOT0_ADDR + described_class::DOS_INT10_STUB_OFFSET, 8, mapped: true)).to eq(
      runner.send(:dos_int10_bootstrap_bytes).first(8)
    )
    expect(runner.read_bytes(described_class::BOOT0_ADDR + described_class::DOS_INT13_STUB_OFFSET, 8, mapped: true)).to eq(
      runner.send(:dos_int13_bootstrap_bytes).first(8)
    )
    expect(described_class::DOS_INT13_SCRATCH_ADDR).to be < 0x0600
  end

  it 'seeds the DOS shortcut with the skipped POST BDA words and diskette parameter vector' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos

    expect(runner.read_bytes(described_class::BDA_EBDA_SEGMENT_ADDR, 2, mapped: false)).to eq([0xC0, 0x9F])
    expect(runner.read_bytes(described_class::BDA_EQUIPMENT_WORD_ADDR, 2, mapped: false)).to eq([0x0D, 0x00])
    expect(runner.read_bytes(described_class::BDA_BASE_MEMORY_WORD_ADDR, 2, mapped: false)).to eq([0x7F, 0x02])
    expect(runner.read_bytes(described_class::BDA_HARD_DISK_COUNT_ADDR, 1, mapped: false)).to eq([0x00])
    expect(runner.read_bytes(described_class::DOS_DISKETTE_PARAM_VECTOR_ADDR, 4, mapped: false)).to eq([0xDE, 0xEF, 0x00, 0xF0])
  end

  it 'keeps the mounted DOS service vectors when the CPU finishes POST' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos
    runner.run(cycles: 1500)

    aggregate_failures do
      {
        0x15 => described_class::DOS_INT15_STUB_OFFSET,
        0x2A => described_class::DOS_INT2A_STUB_OFFSET,
        0x2F => described_class::DOS_INT2F_STUB_OFFSET
      }.each do |vector, offset|
        expect(runner.read_bytes(vector * 4, 4, mapped: false)).to eq([offset, 0xF000].pack('v2').bytes)
      end
    end
  end

  it 'restores the configured interrupt table on a warm CPU reset' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos
    runner.run(cycles: 1500)
    runner.sim.runner_write_memory(0x15 * 4, [1, 2, 3, 4], mapped: false)
    runner.reset
    runner.run(cycles: 1500)
    vector = [described_class::DOS_INT15_STUB_OFFSET, 0xF000].pack('v2').bytes
    expect(runner.read_bytes(0x15 * 4, 4, mapped: false)).to eq(vector)
  end

  it 'starts the BIOS timer tick path during the DOS shortcut handoff', slow: true, timeout: 180 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos

    4.times { runner.run(cycles: 25_000) }

    ticks = runner.read_bytes(0x046C, 4, mapped: false)
      .each_with_index
      .sum { |byte, idx| byte << (8 * idx) }

    expect(ticks).to be > 0
    expect(runner.sim.runner_ao486_last_irq_vector).to eq(0x08)
  end

  it 'enters the DOS boot-sector window after the BIOS handoff' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos

    retired_eips = trace_until(runner, 0x7C00..0x7DFF, limit: 2_500)

    expect(retired_eips.any? { |eip| (0x7C00..0x7DFF).cover?(eip) }).to be(true)
    expect(runner.peek('trace_wr_eip')).to be >= 0x0500
    expect(runner.peek('pipeline_inst__decode_inst__eip')).to be >= 0x0500
  end

  it 'preserves relocated near-call return addresses on the DOS path' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    payload = [
      0xE8, 0x0A, 0x00,
      0x41, 0x42, 0x00,
      0xC6, 0x06, 0x02, 0x06, 0x99,
      0xEB, 0xFE,
      0x5E,
      0x89, 0x36, 0x00, 0x06,
      0x83, 0xC6, 0x03,
      0x56,
      0xC3
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 2_000)

    expect(runner.read_bytes(0x0600, 2, mapped: false)).to eq([0x61, 0x7C])
  end

  it 'returns from the DOS INT 13h bridge back into the relocated boot loader fetch window', timeout: 360 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)
    trace_until(runner, described_class::DOS_INT13_STUB_OFFSET, limit: 8_000)
    trace_until(runner, 0x7C00..0x7DFF, limit: 2_000)
    # Wait for the branch after IRET to clear the bridge from the pipeline.
    trace_until(runner, 0x7DD8, limit: 300)

    expect(runner.peek('trace_wr_eip')).to be >= 0x7C00
    expect(runner.peek('pipeline_inst__decode_inst__eip')).to be >= 0x7C00
    expect(runner.peek('pipeline_inst__read_inst__rd_eip')).to be >= 0x7C00
    expect(runner.peek('pipeline_inst__execute_inst__exe_eip')).to be >= 0x7C00
  end

  it 'preserves the caller frame across a trivial DOS INT 13h reset call' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload = [
      0xFA,                   # cli
      0x31, 0xC0,             # xor ax, ax
      0x8E, 0xD8,             # mov ds, ax
      0xBD, 0x00, 0x7C,       # mov bp, 0x7c00
      0xB8, 0x00, 0x00,       # mov ax, 0x0000
      0xBA, 0x00, 0x00,       # mov dx, 0x0000
      0xCD, 0x13,             # int 0x13
      0x89, 0x2E, 0x00, 0x09, # mov [0x0900], bp
      0xC6, 0x06, 0x02, 0x09, 0x5A, # mov byte [0x0902], 0x5a
      0xEB, 0xFE              # jmp $
    ]
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 3_000)

    expect(runner.read_bytes(0x0900, 2, mapped: false)).to eq([0x00, 0x7C])
    expect(runner.read_bytes(0x0902, 1, mapped: false)).to eq([0x5A])
    expect(runner.peek('trace_wr_eip')).to be >= 0x7C70
  end

  it 'returns from DOS INT 13h when the read buffer overlaps the live boot stack', timeout: 90 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload = [
      0xFA,                   # cli
      0xB8, 0xE0, 0x1F,       # mov ax, 0x1fe0
      0x8E, 0xD0,             # mov ss, ax
      0xBC, 0xA0, 0x7B,       # mov sp, 0x7ba0
      0x31, 0xC0,             # xor ax, ax
      0x8E, 0xD8,             # mov ds, ax
      0xBB, 0x00, 0x00,       # mov bx, 0x0000
      0xB8, 0x80, 0x27,       # mov ax, 0x2780
      0x8E, 0xC0,             # mov es, ax
      0xB8, 0x01, 0x02,       # mov ax, 0x0201
      0xB9, 0x09, 0x09,       # mov cx, 0x0909
      0xBA, 0x00, 0x00,       # mov dx, 0x0000
      0xCD, 0x13,             # int 0x13
      0xC6, 0x06, 0x00, 0x09, 0x5A, # mov byte [0x0900], 0x5a
      0xEB, 0xFE              # jmp $
    ]
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 5_000)

    # CHS 9/0/9 on this 18-sector, two-head image is LBA 332. The
    # interrupted stack sits in the sector at offsets 0x18e through 0x19f.
    sector = File.binread(freedos_path, 512, 332 * 512).bytes
    expect(runner.read_bytes(0x27800, 0x18E, mapped: false)).to eq(sector.first(0x18E))
    expect(runner.read_bytes(0x279A0, 0x60, mapped: false)).to eq(sector.last(0x60))
    expect(runner.read_bytes(0x0900, 1, mapped: false)).to eq([0x5A])
    expect(runner.peek('trace_wr_eip')).to be >= 0x7C7B
    expect(runner.peek('pipeline_inst__decode_inst__eip')).to be >= 0x7C7B
  end

  it 'returns DOS INT 13h AH=08 geometry through the runner-local stub' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload = [
      0xFA,                   # cli
      0x31, 0xC0,             # xor ax, ax
      0x8E, 0xD8,             # mov ds, ax
      0xBD, 0x00, 0x7C,       # mov bp, 0x7c00
      0xB8, 0x00, 0x08,       # mov ax, 0x0800
      0xBA, 0x00, 0x00,       # mov dx, 0x0000
      0xCD, 0x13,             # int 0x13
      0x89, 0x1E, 0x00, 0x09, # mov [0x0900], bx
      0x89, 0x0E, 0x02, 0x09, # mov [0x0902], cx
      0x89, 0x16, 0x04, 0x09, # mov [0x0904], dx
      0xC6, 0x06, 0x06, 0x09, 0x5A, # mov byte [0x0906], 0x5a
      0xEB, 0xFE              # jmp $
    ]
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 3_000)

    # AH=08 returns the 1.44 MB floppy type in BL and the mounted count in DL.
    expect(runner.read_bytes(0x0900, 2, mapped: false)).to eq([0x04, 0x00])
    expect(runner.read_bytes(0x0902, 2, mapped: false)).to eq([0x12, 0x4F])
    expect(runner.read_bytes(0x0904, 2, mapped: false)).to eq([0x01, 0x01])
    expect(runner.read_bytes(0x0906, 1, mapped: false)).to eq([0x5A])
  end

  it 'retargets a cross-line DOS fetch window after a control-flow jump' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    success_addr = 0x0900
    failure_addr = 0x0901
    runner.load_bytes(success_addr, [0x00, 0x00])

    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR
    {
      0x5E => [0xEA, 0x34, 0x7C, 0xE0, 0x1F],
      0x34 => [0x31, 0xC0, 0x8E, 0xD8, 0x90, 0x90, 0x90, 0x90, 0xE9, 0x41, 0x00, 0x90],
      0x40 => [0xC6, 0x06, failure_addr & 0xFF, (failure_addr >> 8) & 0xFF, 0xEE, 0xEB, 0xFE],
      0x80 => [0xC6, 0x06, success_addr & 0xFF, (success_addr >> 8) & 0xFF, 0x5A, 0xEB, 0xFE]
    }.each do |offset, bytes|
      bytes.each_with_index do |byte, idx|
        runner.write_memory(base + offset + idx, byte)
      end
    end

    runner.run(cycles: 3_000)

    expect(runner.read_bytes(success_addr, 1, mapped: false)).to eq([0x5A])
    expect(runner.read_bytes(failure_addr, 1, mapped: false)).to eq([0x00])
    expect(runner.peek('trace_wr_eip')).to be >= 0x7C80
    expect(runner.peek('exception_inst__exc_vector')).to eq(0)
  end

  it 'advances through later DOS loader milestones after the first real INT 13h handoff', timeout: 90 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)
    trace_until(runner, described_class::DOS_INT13_STUB_OFFSET, limit: 8_000)

    handoff_eip = runner.peek('trace_wr_eip')
    later_trace_eips = trace_until(runner, 0x7C00..0x7DFF, limit: 2_000)
    # The next two reads should both return to the loader and advance CHS.
    initial_cx = runner.peek('trace_arch_ecx')
    2.times do
      trace_until(runner, described_class::DOS_INT13_STUB_OFFSET, limit: 2_000)
      later_trace_eips.concat(trace_until(runner, 0x7C00..0x7DFF, limit: 2_000))
    end
    expect(runner.peek('trace_arch_ecx')).to be > initial_cx
    # Wait for the branch after IRET to clear the bridge from the pipeline.
    trace_until(runner, 0x7DD8, limit: 300)

    expect(handoff_eip).to be >= described_class::DOS_INT13_STUB_OFFSET
    expect(later_trace_eips.max).to be >= 0x7C40
    expect(later_trace_eips.any? { |eip| eip >= 0x7C00 }).to be(true)
    expect(runner.peek('pipeline_inst__read_inst__rd_eip')).to be >= described_class::DOS_INT13_STUB_OFFSET
    expect(runner.peek('trace_arch_ecx')).to be > 0
  end

  it 'renders DOS INT 10h teletype output into the text buffer on the real runner path' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    payload = [
      0xB8, 0x03, 0x00,
      0xCD, 0x10,
      0xB8, 0x4F, 0x0E,
      0xCD, 0x10,
      0xB8, 0x4B, 0x0E,
      0xCD, 0x10,
      0xEB, 0xFE
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 2_000)

    expect(runner.read_bytes(0xB8000, 4, mapped: false)).to eq(['O'.ord, 0x07, 'K'.ord, 0x07])
    expect(runner.read_bytes(RHDL::Examples::AO486::DisplayAdapter::CURSOR_BDA, 2, mapped: false)).to eq([0x02, 0x00])
    expect(runner.render_display).to include('OK')
  end

  it 'renders DOS INT 10h write-string output on the real runner path' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    runner.load_bytes(0x0680, 'DOS'.bytes)
    payload = [
      0xB8, 0x03, 0x00,
      0xCD, 0x10,
      0xBB, 0x07, 0x00,
      0xB9, 0x03, 0x00,
      0xBA, 0x00, 0x00,
      0xBD, 0x80, 0x06,
      0x31, 0xC0,
      0x8E, 0xC0,
      0xB8, 0x01, 0x13,
      0xCD, 0x10,
      0xEB, 0xFE
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 2_500)

    expect(runner.read_bytes(0xB8000, 6, mapped: false)).to eq(['D'.ord, 0x07, 'O'.ord, 0x07, 'S'.ord, 0x07])
    expect(runner.read_bytes(RHDL::Examples::AO486::DisplayAdapter::CURSOR_BDA, 2, mapped: false)).to eq([0x03, 0x00])
    expect(runner.render_display).to include('DOS')
  end

  it 'renders the active hardware text page after syncing runtime windows' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.run(cycles: 0)

    page_base = RHDL::Examples::AO486::DisplayAdapter::TEXT_BASE +
      RHDL::Examples::AO486::DisplayAdapter::BUFFER_SIZE
    runner.sim.runner_write_memory(page_base, ['P'.ord, 0x07, '2'.ord, 0x07], mapped: false)
    runner.sim.runner_write_memory(RHDL::Examples::AO486::DisplayAdapter::CURSOR_BDA + 2, [0x01, 0x00], mapped: false)
    runner.sim.runner_write_memory(RHDL::Examples::AO486::DisplayAdapter::VIDEO_PAGE_BDA, [0x01], mapped: false)

    runner.run(cycles: 0)

    expect(runner.render_display.lines.first).to start_with('P_')
  end

  it 'consumes queued keyboard input through DOS INT 16h on the real runner path' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    payload = [
      0xB4, 0x00,
      0xCD, 0x16,
      0xA3, 0x00, 0x06,
      0xEB, 0xFE
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.send_keys("d")
    state = runner.run(cycles: 2_000)

    expect(runner.read_bytes(0x0600, 2, mapped: false)).to eq(['d'.ord, 0x20])
    expect(state[:keyboard_buffer_size]).to eq(0)
  end

  it 'surfaces queued keyboard input through raw PS/2 status/data ports on the real runner path', timeout: 240 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    payload = [
      0xBA, 0x64, 0x00,       # mov dx, 0x64
      0xEC,                   # in al, dx
      0xA2, 0x00, 0x06,       # mov [0x0600], al
      0xBA, 0x60, 0x00,       # mov dx, 0x60
      0xEC,                   # in al, dx
      0xA2, 0x01, 0x06,       # mov [0x0601], al
      0xBA, 0x64, 0x00,       # mov dx, 0x64
      0xEC,                   # in al, dx
      0xA2, 0x02, 0x06,       # mov [0x0602], al
      0xBA, 0x60, 0x00,       # mov dx, 0x60
      0xEC,                   # in al, dx
      0xA2, 0x03, 0x06,       # mov [0x0603], al
      0xBA, 0x64, 0x00,       # mov dx, 0x64
      0xEC,                   # in al, dx
      0xA2, 0x04, 0x06,       # mov [0x0604], al
      0xEB, 0xFE              # jmp $
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.send_keys('dV')
    runner.run(cycles: 2_500)

    expect(runner.read_bytes(0x0600, 5, mapped: false)).to eq([0x19, 0x20, 0x19, 0x2F, 0x18])
    expect(runner.state[:keyboard_buffer_size]).to eq(0)
  end

  it 'executes a boot-sector style REPE CMPSB match on the relocated DOS path', timeout: 240 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    runner.load_bytes(0x0680, 'KERNEL  SYS'.bytes)
    runner.load_bytes(0x0690, 'KERNEL  SYS'.bytes)

    payload = [
      0x31, 0xC0,             # xor ax, ax
      0x8E, 0xD8,             # mov ds, ax
      0x8E, 0xC0,             # mov es, ax
      0xFC,                   # cld
      0xBE, 0x80, 0x06,       # mov si, 0x0680
      0xBF, 0x90, 0x06,       # mov di, 0x0690
      0xB9, 0x0B, 0x00,       # mov cx, 11
      0xF3, 0xA6,             # repe cmpsb
      0x9C,                   # pushf
      0x58,                   # pop ax
      0x89, 0x36, 0x00, 0x06, # mov [0x0600], si
      0x89, 0x3E, 0x02, 0x06, # mov [0x0602], di
      0x89, 0x0E, 0x04, 0x06, # mov [0x0604], cx
      0xA3, 0x06, 0x06,       # mov [0x0606], ax
      0xEB, 0xFE              # jmp $
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 3_000)

    expect(runner.read_bytes(0x0600, 8, mapped: false)).to eq([0x8B, 0x06, 0x9B, 0x06, 0x00, 0x00, 0x46, 0x00])
    expect(runner.peek('exception_inst__exc_vector')).to eq(0)
  end

  it 'decodes FAT12 next-cluster entries on the relocated DOS path', timeout: 240 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    fat = File.binread(runner.dos_path, 10 * 512).byteslice(512, 9 * 512).bytes
    runner.load_bytes(0x0800, fat)
    payload = [
      0x31, 0xC0,             # xor ax, ax
      0x8E, 0xC0,             # mov es, ax
      0xB8, 0x80, 0x00,       # mov ax, 0x0080
      0x8E, 0xD8,             # mov ds, ax
      0xBF, 0x00, 0x06,       # mov di, 0x0600
      0xB8, 0x02, 0x00,       # mov ax, 2
      0x89, 0xC6,             # mov si, ax
      0x01, 0xF6,             # add si, si
      0x01, 0xC6,             # add si, ax
      0xD1, 0xEE,             # shr si, 1
      0xAD,                   # lodsw
      0x80, 0xE4, 0x0F,       # and ah, 0x0f
      0xAB,                   # stosw
      0x31, 0xD2,             # xor dx, dx
      0xB9, 0x10, 0x00,       # mov cx, 16
      0xB8, 0x03, 0x00,       # mov ax, 3
      0x89, 0xC6,             # mov si, ax
      0x01, 0xF6,             # add si, si
      0x01, 0xC6,             # add si, ax
      0xD1, 0xEE,             # shr si, 1
      0xAD,                   # lodsw
      0x73, 0x03,             # jae +3
      0xF7, 0xF1,             # div cx
      0x80, 0xE4, 0x0F,       # and ah, 0x0f
      0xAB,                   # stosw
      0xEB, 0xFE              # jmp $
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 3_000)

    expect(runner.read_bytes(0x0600, 4, mapped: false)).to eq([0x03, 0x00, 0x04, 0x00])
    expect(runner.peek('exception_inst__exc_vector')).to eq(0)
  end

  it 'loads the first KERNEL.SYS cluster through the boot-sector disk helper', timeout: 240 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    target = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x16C
    payload = [
      0x31, 0xC0,             # xor ax, ax
      0x8E, 0xD8,             # mov ds, ax
      0x8E, 0xD0,             # mov ss, ax
      0x8E, 0xC0,             # mov es, ax
      0xBC, 0x00, 0x7B,       # mov sp, 0x7b00
      0xBD, 0x00, 0x07,       # mov bp, 0x0700
      0xC7, 0x46, 0x0B, 0x00, 0x02, # mov word [bp+0x0b], 512
      0xC6, 0x46, 0x18, 0x12, # mov byte [bp+0x18], 18
      0xC6, 0x46, 0x1A, 0x02, # mov byte [bp+0x1a], 2
      0xC6, 0x46, 0x24, 0x00, # mov byte [bp+0x24], 0
      0xC7, 0x46, 0xC0, 0x10, 0x00, # mov word [bp-0x40], 16
      0x31, 0xD2,             # xor dx, dx
      0xB8, 0x21, 0x00,       # mov ax, 33 ; first data sector / cluster 2
      0xBB, 0x00, 0x22,       # mov bx, 0x2200
      0xBF, 0x01, 0x00        # mov di, 1
    ]
    rel = target - (base + payload.length + 3)
    payload.concat([0xE8, rel & 0xFF, (rel >> 8) & 0xFF]) # call 0x7d6c helper
    payload.concat([0xEB, 0xFE])                           # jmp $
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end

    runner.run(cycles: 3_000)

    expected_cluster = File.binread(freedos_path, 16, 33 * 512).bytes
    expect(runner.read_bytes(0x2200, 16, mapped: false)).to eq(expected_cluster)
  end

  it 'installs the DOS INT 1Ah bridge vector during the DOS handoff', timeout: 240 do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    runner.load_dos

    trace_until(runner, 0x7C00, limit: 2_500)

    expect(runner.read_bytes(0x0068, 4, mapped: false)).to eq([described_class::DOS_INT1A_STUB_OFFSET, 0xF000].pack('v2').bytes)
  end

  it 'executes the relocated DOS BPB arithmetic slice without trapping' do
    skip 'IR Compiler not available' unless RHDL::Sim::Native::IR::COMPILER_AVAILABLE

    runner = described_class.new(backend: :compile, headless: true)
    runner.load_bios
    enter_relocated_loader(runner)

    payload = [
      0xBD, 0x00, 0x7C,
      0x8B, 0x76, 0x1C,
      0x8B, 0x7E, 0x1E,
      0x03, 0x76, 0x0E,
      0x83, 0xD7, 0x00,
      0x8A, 0x46, 0x10,
      0x98,
      0xF7, 0x66, 0x16,
      0x8B, 0x5E, 0x0B,
      0xB1, 0x05,
      0xD3, 0xEB,
      0x8B, 0x46, 0x11,
      0x31, 0xD2,
      0xF7, 0xF3,
      0x89, 0x36, 0x00, 0x06,
      0x89, 0x3E, 0x02, 0x06,
      0xA3, 0x04, 0x06,
      0x89, 0x16, 0x06, 0x06,
      0x89, 0x1E, 0x08, 0x06,
      0xEB, 0xFE
    ]
    base = described_class::DOS_RELOCATED_BOOT_SECTOR_ADDR + 0x5E
    payload.each_with_index do |byte, idx|
      runner.write_memory(base + idx, byte)
    end
    runner.run(cycles: 5_000)

    expect(runner.read_bytes(0x0600, 10, mapped: false)).to eq([0x01, 0x00, 0x00, 0x00, 0x0E, 0x00, 0x00, 0x00, 0x10, 0x00])
    expect(runner.peek('exception_inst__exc_vector')).to eq(0)
  end

end
