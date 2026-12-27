# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../../examples/8bit/utilities/runners/arcilator_gpu_runner'

RSpec.describe RHDL::Examples::CPU8Bit::ArcilatorGpuRunner do
  it 'exports one verified HW module for the GPU lowering stage' do
    expect(RHDL::Codegen::CIRCT::Flatten).not_to receive(:to_flat_module)
    expect(RHDL::HDL::CPU::CPU).not_to receive(:to_flat_circt_nodes)
    text = described_class.allocate.send(:cpu_mlir)
    expect(text.scan(/hw\.module @cpu8bit\(/).size).to eq(1)
    expect(text).not_to include('hw.instance', 'firrtl.')
    expect(RHDL::Codegen::CIRCT::Verifier.verify!(text)).not_to be_empty
  end

  it 'lowers the same input on stock Arcilator and resolves every wrapper port' do
    skip 'arcilator is required' unless HdlToolchain.which('arcilator')

    Dir.mktmpdir do |dir|
      runner = described_class.allocate
      path = File.join(dir, 'cpu.mlir')
      state = File.join(dir, 'state.json')
      wrapper = File.join(dir, 'wrapper.cpp')
      File.write(path, runner.send(:cpu_mlir))
      command = RHDL::Codegen::CIRCT::Tooling.arcilator_command!(
        mlir_path: path, state_file: state, out_path: File.join(dir, 'cpu.ll'),
        extra_args: described_class::ARC_FLAGS
      )
      log, status = Open3.capture2e(*command)
      expect(status.success?).to be(true), log
      runner.send(:write_wrapper, wrapper, state)
      expect(File.read(wrapper)).to include('cpu8bit_eval')
    end
  end

  it 'executes and reopens the wrapper on stock Arcilator, including a reset after halt', timeout: 120 do
    skip 'arcilator and an LLVM compiler are required' unless HdlToolchain.which('arcilator') &&
      (HdlToolchain.which('clang') || HdlToolchain.which('llc'))

    Dir.mktmpdir('cpu8bit-arc') do |dir|
      runner = described_class.allocate
      design = runner.send(:cpu_design)
      build = -> { runner.send(:build_model, design, backend: :arcilator, options: [], cache: dir) }
      expect(runner).to receive(:compile_with_arcilator).once.and_call_original
      model = build.call
      expect(build.call.model_id).to eq(model.model_id)
      expect(model.manifest.fetch('mlir_sha256')).to eq(Digest::SHA256.hexdigest(design.mlir))

      runner.send(:load_library, model)
      runner.reset
      runner.poke('pc_reg__q', 0x120)
      runner.evaluate
      expect(runner.peek('pc_out')).to eq(0x120)
      runner.reset
      # LDI 0x55, STA 0x40, HLT
      expect(runner.runner_load_memory([0xa0, 0x55, 0x21, 0x40, 0xf0])).to be(true)
      runner.runner_run_cycles(300)
      expect(runner.peek('halted')).to eq(1)
      expect(runner.peek('acc_out')).to eq(0x55)
      expect(runner.peek('pc_out')).to eq(4)
      expect(runner.runner_read_memory(0x40, 1)).to eq([0x55])
      runner.reset
      expect(runner.peek('halted')).to eq(0)
      expect(runner.peek('pc_out')).to eq(0)
      expect(runner.runner_read_memory(0x40, 1)).to eq([0x55])
    end
  end

  describe '.detect_gpu_option_tokens' do
    around do |example|
      original = ENV['RHDL_ARCILATOR_GPU_OPTION']
      begin
        example.run
      ensure
        ENV['RHDL_ARCILATOR_GPU_OPTION'] = original
      end
    end

    it 'prefers explicit environment override' do
      ENV['RHDL_ARCILATOR_GPU_OPTION'] = '--lowering=arc-to-gpu --emit-metal'

      tokens = described_class.detect_gpu_option_tokens('arcilator help text without gpu option')
      expect(tokens).to eq(['--lowering=arc-to-gpu', '--emit-metal'])
    end

    it 'detects ArcToGPU option from arcilator help text' do
      tokens = described_class.detect_gpu_option_tokens("Usage:\n  --arc-to-gpu  Lower ARC dialect to GPU\n")
      expect(tokens).to eq(['--arc-to-gpu'])
    end
  end

  describe '.status' do
    before do
      allow(described_class).to receive(:macos_host?).and_return(false)
      allow(described_class).to receive(:command_success?).and_return(true)
    end

    it 'reports ready when tools and gpu option are available' do
      allow(described_class).to receive(:command_available?).and_return(true)
      allow(described_class).to receive(:command_output).with(%w[arcilator --help]).and_return('--arc-to-gpu')

      status = described_class.status
      expect(status[:ready]).to be(true)
      expect(status[:missing_tools]).to eq([])
      expect(status[:missing_capabilities]).to eq([])
      expect(status[:gpu_option_tokens]).to eq(['--arc-to-gpu'])
    end

    it 'reports missing ArcToGPU capability when no gpu option is present' do
      allow(described_class).to receive(:command_available?).and_return(true)
      allow(described_class).to receive(:command_output).with(%w[arcilator --help]).and_return('--help')

      status = described_class.status
      expect(status[:ready]).to be(false)
      expect(status[:missing_capabilities]).to include(/ArcToGPU/)
    end
  end
end
