# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

require_relative '../../../../../examples/ao486/utilities/runners/arcilator_runner'

RSpec.describe RHDL::Examples::AO486::ArcilatorRunner do
  it 'ignores workspace locations only on the Arcilator copy and preserves hardware changes' do
    compile = lambda do |constant|
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'core.mlir')
        source = <<~MLIR
          hw.module @cpu(in %clock : !seq.clock, out q : i8) {
            %value = hw.constant #{constant} : i8 loc("#{path}":2:5)
            %program_counter = seq.firreg %value clock %clock : i8
            hw.output %program_counter : i8
          }
        MLIR
        File.write(path, source)
        result = RHDL::Examples::AO486::HdlModel.arcilator_input(path)
        expect(File.read(path)).to eq(source)
        File.read(result)
      end
    end

    original = compile.call(42)
    expect(original).to include('program_counter')
    expect(original).to eq(compile.call(42))
    expect(original).not_to eq(compile.call(99))
  end

  it 'passes flattened, canonicalized hardware to Arcilator for lowering' do
    status = instance_double(Process::Status, success?: true)

    Dir.mktmpdir('ao486_arcilator_runner_spec') do |dir|
      arc_dir = File.join(File.expand_path(dir), 'arc')
      input_path = File.join(arc_dir, '06.cpu_parity.flattened.cleaned.hwseq.mlir')
      runner = described_class.new(headless: true)

      expect(RHDL::Codegen::CIRCT::Tooling).to receive(:arcilator_command)
        .with(hash_including(mlir_path: input_path)).and_return(['true'])
      expect(RHDL::Codegen::CIRCT::Tooling).to receive(:prepare_arcilator_input_from_circt_mlir).with(
        mlir_path: File.join(File.expand_path(dir), 'cpu_parity.mlir'),
        work_dir: arc_dir,
        base_name: 'cpu_parity',
        top: 'ao486'
      ).and_return(
        success: true,
        arcilator_input_mlir_path: input_path
      )
      allow(Open3).to receive(:capture3).with('true').and_return(['', '', status])
      allow(runner).to receive(:parse_state_file!).and_return(module_name: 'ao486', state_size: 1, offsets: {})
      allow(runner).to receive(:write_arcilator_trace_harness)
      allow(runner).to receive(:prepare_harness_executable!)

      runner.send(:build_imported_parity!, "hw.module @ao486() { hw.output }\n", work_dir: dir)
    end
  end

  it 'builds a reusable native harness with llc when both toolchains are available' do
    runner = described_class.new(headless: true)
    allow(runner).to receive(:tool_available?).and_return(true)
    expect(runner).to receive(:run_cmd!).with(
      %w[llc -filetype=obj -O0 -relocation-model=pic cpu.ll -o cpu.o]
    ).ordered
    expect(runner).to receive(:run_cmd!).with(%w[c++ -std=c++17 -O0 tb.cpp cpu.o -o cpu]).ordered

    runner.send(:prepare_harness_executable!, ll_path: 'cpu.ll', harness_path: 'tb.cpp',
                obj_path: 'cpu.o', bin_path: 'cpu', linked_bc_path: 'cpu.bc')
  end

  it 'can still link the harness for lli without a native compiler' do
    runner = described_class.new(headless: true)
    allow(runner).to receive(:tool_available?) { |tool| %w[clang++ lli llvm-link].include?(tool) }
    expect(runner).to receive(:run_cmd!).with(
      %w[clang++ -std=c++17 -O0 -S -emit-llvm tb.cpp -o tb.harness.ll]
    ).ordered
    expect(runner).to receive(:run_cmd!).with(%w[llvm-link cpu.ll tb.harness.ll -o cpu.bc]).ordered

    runner.send(:prepare_harness_executable!, ll_path: 'cpu.ll', harness_path: 'tb.cpp',
                obj_path: 'cpu.o', bin_path: 'cpu', linked_bc_path: 'cpu.bc')
  end
end
