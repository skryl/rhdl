# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/cli'

RSpec.describe RHDL::CLI::Tasks::BenchmarkTask do
  def netlist_interpreter_available?
    RHDL::Sim::Native::Netlist::INTERPRETER_AVAILABLE
  rescue LoadError, NameError
    false
  end

  describe 'initialization' do
    it 'can be instantiated with no options' do
      expect { described_class.new }.not_to raise_error
    end

    it 'can be instantiated with type: :gates' do
      expect { described_class.new(type: :gates) }.not_to raise_error
    end

    it 'can be instantiated with type: :tests' do
      expect { described_class.new(type: :tests) }.not_to raise_error
    end

    it 'can be instantiated with type: :timing' do
      expect { described_class.new(type: :timing) }.not_to raise_error
    end

    it 'can be instantiated with type: :quick' do
      expect { described_class.new(type: :quick) }.not_to raise_error
    end

    it 'can be instantiated with lanes option' do
      expect { described_class.new(type: :gates, lanes: 8) }.not_to raise_error
    end

    it 'can be instantiated with cycles option' do
      expect { described_class.new(type: :gates, cycles: 1000) }.not_to raise_error
    end

    it 'can be instantiated with count option' do
      expect { described_class.new(type: :tests, count: 10) }.not_to raise_error
    end

    it 'can be instantiated with pattern option' do
      expect { described_class.new(type: :tests, pattern: 'spec/rhdl/') }.not_to raise_error
    end
  end

  describe '#run' do
    context 'with type: :gates' do
      before(:each) do
        skip 'Netlist interpreter backend unavailable' unless netlist_interpreter_available?
      end

      it 'starts gate benchmark without error' do
        task = described_class.new(type: :gates, lanes: 2, cycles: 10)
        expect { task.run }.to output(/Gate-level Simulation Benchmark/).to_stdout
      end

      it 'respects lanes and cycles parameters' do
        task = described_class.new(type: :gates, lanes: 4, cycles: 50)
        expect { task.run }.to output(/Lanes: 4/).to_stdout
      end
    end

    context 'with type: :web_apple2' do
      it 'dispatches to benchmark_web_apple2' do
        task = described_class.new(type: :web_apple2)
        expect(task).to receive(:benchmark_web_apple2)
        task.run
      end
    end

    context 'with type: :web_riscv' do
      it 'dispatches to benchmark_web_riscv' do
        task = described_class.new(type: :web_riscv)
        expect(task).to receive(:benchmark_web_riscv)
        task.run
      end
    end

    context 'with type: :cpu8bit' do
      it 'dispatches to benchmark_cpu8bit' do
        task = described_class.new(type: :cpu8bit)
        expect(task).to receive(:benchmark_cpu8bit)
        task.run
      end
    end
  end

  {
    web_apple2: :prepare_web_wasm_backends,
    web_riscv: :prepare_web_riscv_wasm_backends
  }.each do |type, prepare|
    describe "#{type} workload status" do
      let(:task) { described_class.new(type: type, cycles: 100) }
      let(:backends) { [{ name: 'Compiler', wasm_path: 'compiler.wasm' }] }
      let(:report) do
        { ok: true, cycles: 100, wasm_size: 1024, init_ms: 1, run_ms: 2,
          final_pc: 32, signal_count: 8, cycles_per_sec: 50_000 }
      end
      let(:success) { instance_double(Process::Status, success?: true) }

      before do
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('RHDL_BENCH_BACKENDS').and_return(nil)
        allow(File).to receive(:exist?).and_call_original
        allow(File).to receive(:exist?).with(/\.(?:bin|rom|img)\z/).and_return(true)
        allow(task).to receive(:command_available?).with('bun').and_return(true)
        allow(task).to receive(prepare).and_return(backends)
        allow(Open3).to receive(:capture2e).and_return([report.to_json, success])
      end

      it 'allows optional backends to be absent during discovery' do
        expect { task.run }.to output(/Compiler\s+OK/).to_stdout
        backends.clear
        expect { task.run }.to output(/No WASM backends available/).to_stdout
      end

      it 'reports available timings but rejects an incomplete explicit selection' do
        allow(ENV).to receive(:[]).with('RHDL_BENCH_BACKENDS').and_return('compiler,verilator')
        expect do
          expect { task.run }.to raise_error(RuntimeError, /Unavailable requested backends: verilator/)
        end.to output(/Compiler\s+OK/).to_stdout
      end

      it 'rejects an explicit selection even when no backends could be prepared' do
        allow(ENV).to receive(:[]).with('RHDL_BENCH_BACKENDS').and_return('Compiler, unknown')
        backends.clear
        expect do
          expect { task.run }.to raise_error(RuntimeError, /Unavailable requested backends: compiler, unknown/)
        end.to output(/No WASM backends available/).to_stdout
      end

      it 'requires the benchmark runtime even during automatic discovery' do
        allow(task).to receive(:command_available?).with('bun').and_return(false)
        expect { task.run }.to raise_error(RuntimeError, /Bun is required/)
      end

      it 'runs the remaining comparison and fails after printing the summary' do
        backends << { name: 'Verilator', wasm_path: 'verilator.wasm' }
        failure = instance_double(Process::Status, success?: false)
        allow(Open3).to receive(:capture2e).and_return(['execution failed', failure], [report.to_json, success])
        expect do
          expect { task.run }.to raise_error(RuntimeError, /Failed web benchmarks: Compiler/)
        end.to output(/Compiler\s+FAIL.*Verilator\s+OK/m).to_stdout
      end

      it 'rejects a short run even when the subprocess succeeded' do
        allow(Open3).to receive(:capture2e).and_return([report.merge(cycles: 99).to_json, success])
        expect do
          expect { task.run }.to raise_error(RuntimeError, /Failed web benchmarks: Compiler/)
        end.to output(/Incomplete benchmark: 99 of 100/).to_stdout
      end
    end
  end

  describe '#benchmark_gates' do
    before(:each) do
      skip 'Netlist interpreter backend unavailable' unless netlist_interpreter_available?
    end

    it 'runs gate benchmark and reports results' do
      task = described_class.new(type: :gates, lanes: 2, cycles: 10)
      expect { task.benchmark_gates }.to output(/Result:/).to_stdout
    end
  end

  describe 'environment variables' do
    before(:each) do
      skip 'Netlist interpreter backend unavailable' unless netlist_interpreter_available?
    end

    it 'respects RHDL_BENCH_LANES environment variable' do
      original_lanes = ENV['RHDL_BENCH_LANES']
      ENV['RHDL_BENCH_LANES'] = '16'

      task = described_class.new(type: :gates, cycles: 10)
      expect { task.benchmark_gates }.to output(/Lanes: 16/).to_stdout

      ENV['RHDL_BENCH_LANES'] = original_lanes
    end

    it 'respects RHDL_BENCH_CYCLES environment variable' do
      original_cycles = ENV['RHDL_BENCH_CYCLES']
      ENV['RHDL_BENCH_CYCLES'] = '200'

      task = described_class.new(type: :gates, lanes: 2)
      expect { task.benchmark_gates }.to output(/Cycles: 200/).to_stdout

      ENV['RHDL_BENCH_CYCLES'] = original_cycles
    end
  end

  describe 'private methods' do
    let(:task) { described_class.new(type: :tests) }

    describe '#rspec_cmd' do
      it 'returns a command string' do
        cmd = task.send(:rspec_cmd)
        expect(cmd).to be_a(String)
      end
    end

    it 'benchmarks the same binary plans that the web runners load' do
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with(/\.(?:rhdp|json)\z/).and_return(true)
      allow(File).to receive(:exist?).with(/ir_compiler.*\.wasm\z/).and_return(true)
      expect(task.send(:prepare_web_wasm_backends, [:compiler]).first)
        .to include(plan_path: end_with('/apple2/ir/apple2.rhdp'))
      expect(task.send(:prepare_web_riscv_wasm_backends, [:compiler]).first)
        .to include(plan_path: end_with('/riscv/ir/riscv.rhdp'))
    end

    describe '#prepare_web_riscv_wasm_backends' do
      it 'includes verilator backend when riscv_verilator.wasm exists' do
        benchmark_task_path = described_class.instance_method(:prepare_web_riscv_wasm_backends).source_location.first
        project_root = File.expand_path('../../../..', File.dirname(benchmark_task_path))
        verilator_wasm = File.join(project_root, 'web', 'assets', 'pkg', 'riscv_verilator.wasm')

        allow(File).to receive(:exist?).and_call_original
        allow(File).to receive(:exist?).with(verilator_wasm).and_return(true)

        backends = task.send(:prepare_web_riscv_wasm_backends, [:verilator])
        expect(backends).to contain_exactly(
          include(
            name: 'Verilator',
            wasm_path: verilator_wasm,
            plan_path: nil
          )
        )
      end
    end
  end
end
