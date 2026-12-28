# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

require_relative './headless_runtime_support'

RSpec.describe GameboyImportHeadlessRuntimeSupport do
  let(:helper) do
    Object.new.tap do |obj|
      obj.extend(described_class)
    end
  end

  it 'drives Arcilator from the saved core without reimporting staged Verilog' do
    require_relative '../../../../examples/gameboy/utilities/runners/arcilator_runner'
    expect(RHDL::Examples::GameBoy::ArcilatorRunner).to receive(:new).with(hash_including(
      hdl_dir: 'imported', use_core_mlir: true, jit: false
    ))
    helper.build_headless_runner_for_leg(leg: :arcilator_core, out_dir: 'imported')
  end

  it 'explicitly selects normalized firtool output for the normalized comparison' do
    expect(RHDL::Examples::GameBoy::HeadlessRunner).to receive(:new).with(hash_including(
      mode: :verilog, use_normalized_verilog: true
    ))
    helper.build_headless_runner_for_leg(leg: :normalized, out_dir: 'imported')
  end

  it 'forces a new RHDL export even if an older Verilog export exists' do
    Dir.mktmpdir do |dir|
      cache = File.join(dir, '.parity_raised_verilog')
      FileUtils.mkdir_p(cache)
      File.write(File.join(cache, 'gameboy.v'), 'stale')
      expect(RHDL::Examples::GameBoy::HeadlessRunner).to receive(:new).with(
        mode: :verilog, hdl_dir: dir, top: 'Gameboy', use_rhdl_source: true
      )
      helper.build_headless_runner_for_leg(leg: :raised, out_dir: dir)
    end
  end

  it 'isolates the entire raised Ruby hierarchy from source and runtime artifacts' do
    Dir.mktmpdir do |dir|
      out = File.join(dir, 'import')
      FileUtils.mkdir_p(File.join(out, 'cpu'))
      %w[gameboy.rb cpu/registers.rb import_report.json gb.core.mlir cpu/registers.v].each do |name|
        File.write(File.join(out, name), name)
      end
      allow(helper).to receive(:stable_import_dirs).with('fixture').and_return([out, dir])
      expect(helper).to receive(:import_gameboy!).with(out_dir: out, workspace: dir, emit_runtime_json: false)
      sources = helper.import_runtime_sources!('fixture')
      root = sources.fetch(:raised)

      expect(sources.fetch(:ir)).to eq(root)
      %i[staged normalized arcilator arcilator_core].each { |leg| expect(sources.fetch(leg)).to eq(out) }
      expect(Dir.glob('**/*', base: root)).to contain_exactly('cpu', 'cpu/registers.rb', 'gameboy.rb')
      expect(File.read(File.join(root, 'cpu/registers.rb'))).to eq('cpu/registers.rb')
    end
  end

  it 'compares all three Verilator sources unless a pair is explicitly selected' do
    expect(helper.verilator_parity_legs('')).to eq(%i[staged normalized raised])
    expect(helper.verilator_parity_legs(' Staged,raised ')).to eq(%i[staged raised])
  end

  it 'does not count an empty or single-source capture as parity' do
    [',', 'staged', 'normalized,normalized'].each do |selection|
      expect { helper.verilator_parity_legs(selection) }.to raise_error(ArgumentError, /two distinct/)
    end
    expect { helper.verilator_parity_legs('staged,unknown') }.to raise_error(ArgumentError, /unknown/i)
  end

  it 'requires trace progress and a nonempty sample comparison' do
    expect { helper.compare_trace_prefix([], [], limit: 0) }.to raise_error(ArgumentError, /positive/)
    expect do
      helper.collect_runtime_capture(nil, rom_bytes: '', trace_cycles: 32, trace_sample_every: 0, total_cycles: 32)
    end.to raise_error(ArgumentError, /positive/)
  end

  describe '#expect_runtime_parity!' do
    let(:capture) do
      {
        trace: [{ cycles: 128, pc: 1 }],
        video: { frame_count: 2, nonzero_pixels: 123, hash: '1234' },
        final_state: { cycles: 500_000, pc: 0x8000 }
      }
    end

    def compare(captures, require_frame: true)
      helper.expect_runtime_parity!(captures, limit: 1, cycles: 500_000, require_frame: require_frame)
    end

    it 'compares the CPU state after the trace window even when the video matches' do
      changed = capture.merge(final_state: { cycles: 500_000, pc: 0x8001 })
      expect { compare({ staged: capture, raised: changed }) }.to raise_error(
        RSpec::Expectations::ExpectationNotMetError, /staged vs raised final state.*pc/
      )
    end

    it 'requires a completed frame for full runs and permits short boot traces' do
      early = capture.merge(video: capture[:video].merge(frame_count: 0))
      pair = { staged: early, ir: early }
      expect { compare(pair) }.to raise_error(RSpec::Expectations::ExpectationNotMetError, /completed frame/)
      expect { compare(pair, require_frame: false) }.not_to raise_error
    end

    it 'detects two backends that stopped early at the same cycle' do
      short = capture.merge(final_state: { cycles: 128 })
      expect { compare({ staged: short, ir: short }) }.to raise_error(
        RSpec::Expectations::ExpectationNotMetError, /128.*500000 cycles/
      )
    end
  end

  describe '#sampled_state' do
    it 'detects a bus address reported as the PC even when the CPU is at zero' do
      headless = instance_double(
        'RHDL::Examples::GameBoy::HeadlessRunner',
        cpu_state: { pc: 0xFF0F }, debug_state: { gb_core_cpu_pc: 0, gb_core_cpu_ir: 0 },
        frame_count: 0, cycle_count: 128
      )

      expect { helper.sampled_state(headless) }.to raise_error(
        /PC mismatch.*128.*FF0F.*0000/
      )
    end

    it 'rejects a missing timing probe instead of counting it as a sampled zero' do
      headless = instance_double(
        'RHDL::Examples::GameBoy::HeadlessRunner', cpu_state: { pc: 0 },
        debug_state: { gb_core_cpu_pc: 0, gb_core_cpu_ir: 0 }, frame_count: 0, cycle_count: 128
      )
      expect { helper.sampled_state(headless) }.to raise_error(KeyError, /gb_core_cpu_tstate/)
    end

    it 'uses cpu_state pc when the layout lacks a debug register' do
      headless = instance_double(
        'RHDL::Examples::GameBoy::HeadlessRunner',
        cpu_state: { pc: 0x8000, cycles: 128 },
        frame_count: 0,
        cycle_count: 128
      )

      allow(helper).to receive(:runtime_debug_snapshot).with(headless).and_return(
        gb_core_cpu_pc: nil,
        gb_core_cpu_ir: 0x6C,
        gb_core_cpu_tstate: 0,
        gb_core_cpu_mcycle: 1,
        gb_core_cpu_addr: 0,
        gb_core_cpu_rd_n: 1,
        gb_core_cpu_wr_n: 1,
        gb_core_cpu_m1_n: 1
      )

      expect(helper.sampled_state(headless)).to include(
        pc: 0x8000,
        opcode: 0x6C,
        tstate: 0,
        mcycle: 1,
        addr: 0,
        rd_n: 1,
        wr_n: 1,
        m1_n: 1,
        frame_count: 0,
        cycles: 128
      )
    end
  end
end
