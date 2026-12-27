# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/cli'
require 'tmpdir'

RSpec.describe RHDL::CLI::Tasks::NativeTask do
  describe 'constants' do
    it 'defines EXTENSIONS' do
      expect(described_class::EXTENSIONS).to be_a(Hash)
      expect(described_class::EXTENSIONS.keys).to include(
        :isa_simulator,
        :netlist_interpreter,
        :netlist_jit,
        :netlist_compiler,
        :ir_interpreter,
        :ir_jit,
        :ir_compiler
      )
    end

    it 'uses fiddle libs for native backends' do
      expect(described_class::EXTENSIONS[:isa_simulator][:artifact]).to eq(:fiddle_lib)
      expect(described_class::EXTENSIONS[:netlist_interpreter][:artifact]).to eq(:fiddle_lib)
      expect(described_class::EXTENSIONS[:netlist_jit][:artifact]).to eq(:fiddle_lib)
      expect(described_class::EXTENSIONS[:netlist_compiler][:artifact]).to eq(:fiddle_lib)
    end
  end

  describe 'initialization' do
    it 'can be instantiated with no options' do
      expect { described_class.new }.not_to raise_error
    end

    it 'can be instantiated with build option' do
      expect { described_class.new(build: true) }.not_to raise_error
    end

    it 'can be instantiated with clean option' do
      expect { described_class.new(clean: true) }.not_to raise_error
    end

    it 'can be instantiated with check option' do
      expect { described_class.new(check: true) }.not_to raise_error
    end
  end

  describe '#run' do
    context 'with check option' do
      it 'displays native simulator status' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/ISA Simulator/).to_stdout
      end

      it 'probes only the requested backend without using a stale availability constant' do
        ir = RHDL::Sim::Native::IR
        available = ir.sim_backend_available?(ir::COMPILER_LIB_PATH)
        stub_const('RHDL::Sim::Native::IR::COMPILER_AVAILABLE', !available)
        task = described_class.new(check: true, target: 'ir_compiler')
        status = available ? 'AVAILABLE' : 'NOT AVAILABLE'

        output = capture_stdout { expect(task.run).to be(available) }
        expect(output.lines.first.strip).to eq("IR Compiler (AOT): #{status}")
        expect(output).not_to match(/ISA Simulator|IR Interpreter/)
      end
    end

    context 'with clean option' do
      it 'can be called' do
        task = described_class.new(clean: true)

        # Mock FileUtils to avoid actually cleaning built extensions
        allow(FileUtils).to receive(:rm_rf)

        # Clean should not raise even if directories don't exist
        expect { task.run }.to output(/cleaned/).to_stdout
      end
    end
  end

  %i[check build clean available?].each do |action|
    it "rejects an unknown target for #{action}" do
      task = described_class.new(target: 'ir_typo')
      expect { task.public_send(action) }.to raise_error(ArgumentError, /unknown native extension.*ir_typo/i)
    end
  end

  describe '#check' do
    let(:task) { described_class.new(check: true) }

    it 'displays native simulator status' do
      expect { task.check }.to output(/ISA Simulator/).to_stdout
    end

    it 'reports a killed library probe even with Ruby warnings disabled as in pspec' do
      verbosity = $VERBOSE
      $VERBOSE = nil
      status = instance_double(Process::Status, success?: nil, signaled?: true, termsig: 7)
      allow(Open3).to receive(:capture2).and_return(['', status])
      expect { expect(task.check).to be(false) }.to output(/signal 7/).to_stderr
      expect { expect(task.available?).to be(false) }.not_to output.to_stderr
    ensure
      $VERBOSE = verbosity
    end

    it 'returns true or false' do
      result = nil
      capture_stdout { result = task.check }
      expect([true, false]).to include(result)
    end
  end

  describe '#clean' do
    let(:task) { described_class.new(clean: true) }

    it 'displays cleaned message' do
      # Mock FileUtils to avoid actually cleaning built extensions
      allow(FileUtils).to receive(:rm_rf)

      expect { task.clean }.to output(/cleaned/).to_stdout
    end
  end

  describe '#available?' do
    let(:task) { described_class.new }

    it 'returns a boolean' do
      result = task.available?
      expect([true, false]).to include(result)
    end
  end

  describe 'private methods' do
    let(:task) { described_class.new }
    let(:ext) { described_class::EXTENSIONS[:isa_simulator] }

    describe '#host_os' do
      it 'returns a string' do
        result = task.send(:host_os)
        expect(result).to be_a(String)
      end
    end

    describe '#src_lib_name' do
      it 'returns library name based on platform' do
        result = task.send(:src_lib_name, ext)
        expect(result).to match(/libisa_simulator_native\.(so|dylib)|isa_simulator_native\.dll/)
      end
    end

    describe '#dst_lib_name' do
      it 'returns target library name based on platform' do
        result = task.send(:dst_lib_name, ext)
        expect(result).to match(/isa_simulator_native\.(so|dylib|dll)/)
      end
    end

    describe '#src_lib_path' do
      it 'returns path under target/release' do
        result = task.send(:src_lib_path, ext)
        expect(result).to include('target')
        expect(result).to include('release')
      end
    end

    describe '#dst_lib_path' do
      it 'returns path under lib directory' do
        result = task.send(:dst_lib_path, ext)
        expect(result).to include('lib')
      end
    end

    describe '#build_extension' do
      it 'keeps the previous library intact for processes using it during a rebuild' do
        Dir.mktmpdir('native_task_rebuild') do |dir|
          ext = described_class::EXTENSIONS[:ir_compiler].merge(ext_dir: dir)
          source = task.send(:src_lib_path, ext)
          target = task.send(:dst_lib_path, ext)
          FileUtils.mkdir_p([File.dirname(source), File.dirname(target)])
          File.binwrite(source, 'rebuilt')
          File.binwrite(target, 'original')
          expect(task).to receive(:system).with('cargo', 'build', '--locked', '--release').and_return(true)

          File.open(target, 'rb') do |loaded|
            capture_stdout { task.send(:build_extension, :ir_compiler, ext) }
            expect(File.binread(target)).to eq('rebuilt')
            expect(loaded.read).to eq('original')
          end
        end
      end

      it 'skips the copy step when the built library path already matches the load path' do
        Dir.mktmpdir('native_task_build_extension_spec') do |dir|
          ext = described_class::EXTENSIONS[:ir_compiler].merge(ext_dir: dir)
          lib_path = File.join(dir, 'libir_compiler.dylib')
          File.binwrite(lib_path, 'compiled')

          allow(task).to receive(:ensure_dir)
          allow(task).to receive(:puts_header)
          expect(task).to receive(:system).with('cargo', 'build', '--locked', '--release').and_return(true)
          allow(task).to receive(:src_lib_path).with(ext).and_return(lib_path)
          allow(task).to receive(:dst_lib_path).with(ext).and_return(lib_path)
          allow(FileUtils).to receive(:cp)

          expect { task.send(:build_extension, :ir_compiler, ext) }.to output(/Built:/).to_stdout
          expect(FileUtils).not_to have_received(:cp)
        end
      end
    end
  end

  private

  def capture_stdout
    original_stdout = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original_stdout
  end
end
