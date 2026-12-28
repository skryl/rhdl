# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/cli'

RSpec.describe RHDL::CLI::Tasks::DepsTask do
  def stub_dependency_environment(task, firtool: true, arcilator: true, circt_verilog: true, llc: true)
    allow(RHDL::Codegen::CIRCT::Host).to receive(:executable)
    allow(task).to receive(:circt_host_missing).and_return([])
    allow(task).to receive(:command_available?).and_return(false)
    allow(task).to receive(:command_available?).with('iverilog').and_return(true)
    allow(task).to receive(:command_available?).with('verilator').and_return(true)
    allow(task).to receive(:command_available?).with('dot').and_return(true)
    allow(task).to receive(:command_available?).with('bun').and_return(true)
    allow(task).to receive(:command_available?).with('firtool').and_return(firtool)
    allow(task).to receive(:command_available?).with('arcilator').and_return(arcilator)
    allow(task).to receive(:command_available?).with('circt-verilog').and_return(circt_verilog)
    allow(task).to receive(:command_available?).with('llc').and_return(llc)

    allow(task).to receive(:command_healthy?).and_return(false)
    allow(task).to receive(:command_healthy?).with('firtool', 'firtool --version').and_return(firtool)
    allow(task).to receive(:command_healthy?).with('arcilator', 'arcilator --version').and_return(arcilator)
    allow(task).to receive(:command_healthy?).with('circt-verilog', 'circt-verilog --version').and_return(circt_verilog)
    allow(task).to receive(:command_healthy?).with('circt-opt', 'circt-opt --version').and_return(true)
    allow(task).to receive(:command_healthy?).with('llc', 'llc --version').and_return(llc)

    allow(task).to receive(:command_output_first_line).and_return('installed')
    allow(task).to receive(:command_output_first_line).with('firtool --version').and_return('firtool-1.62.0')

    allow(task).to receive(:`).and_call_original
    allow(task).to receive(:`).with('iverilog -V 2>&1').and_return("Icarus Verilog version 11.0 (stable)\n")
    allow(task).to receive(:`).with('verilator --version 2>&1').and_return("Verilator 4.038 2020-07-11\n")
    allow(task).to receive(:`).with('firtool --version 2>&1').and_return("firtool-1.62.0\n")
    allow(task).to receive(:`).with('dot -V 2>&1').and_return("dot - graphviz version 2.43.0\n")
    allow(task).to receive(:`).with('bun --version 2>&1').and_return("1.3.0\n")
  end

  describe 'initialization' do
    it 'can be instantiated with no options' do
      expect { described_class.new }.not_to raise_error
    end

    it 'can be instantiated with check option' do
      expect { described_class.new(check: true) }.not_to raise_error
    end

    it 'can be instantiated with check_gpu option' do
      expect { described_class.new(check_gpu: true) }.not_to raise_error
    end
  end

  describe '#run' do
    context 'with check_gpu option' do
      it 'dispatches to gpu toolchain check' do
        task = described_class.new(check_gpu: true)
        allow(task).to receive(:check_gpu_status).and_return(true)

        task.run
        expect(task).to have_received(:check_gpu_status).with(strict: false)
      end

      it 'passes strict flag through to gpu toolchain check' do
        task = described_class.new(check_gpu: true, strict_gpu: true)
        allow(task).to receive(:check_gpu_status).and_return(true)

        task.run
        expect(task).to have_received(:check_gpu_status).with(strict: true)
      end
    end

    context 'with check option' do
      it 'displays dependency status' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/Test Dependencies Status/).to_stdout
      end

      it 'shows ruby in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/ruby/).to_stdout
      end

      it 'shows bundler in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/bundler/).to_stdout
      end

      it 'shows optional dependencies' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/iverilog/).to_stdout
      end

      it 'shows verilator in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/verilator/).to_stdout
      end

      it 'shows arcilator tools in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/firtool/).to_stdout
      end

      it 'shows circt-verilog in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/circt-verilog/).to_stdout
      end

      it 'shows ghdl in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/ghdl/).to_stdout
      end

      it 'shows ghdl-synth capability in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/ghdl-synth/).to_stdout
      end

      it 'shows arcilator in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/arcilator/).to_stdout
      end

      it 'shows mlir-opt in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/mlir-opt/).to_stdout
      end

      it 'shows spirv-cross in dependency check' do
        task = described_class.new(check: true)

        expect { task.run }.to output(/spirv-cross/).to_stdout
      end
    end

    context 'without check option (install)' do
      let(:task) { described_class.new }

      before do
        stub_dependency_environment(task)
      end

      it 'displays platform information' do
        expect { task.run }.to output(/Platform:/).to_stdout
      end

      it 'checks for iverilog availability' do
        expect { task.run }.to output(/iverilog/).to_stdout
      end

      it 'checks for verilator availability' do
        expect { task.run }.to output(/verilator/).to_stdout
      end

      it 'builds both host variants even with an existing pinned toolchain' do
        host = RHDL::Codegen::CIRCT::Host
        expect(host).to receive(:executable).with(no_args)
        expect(host).to receive(:executable).with('materialize-initializers')
        task.install_circt
      end

      it 'installs the CIRCT toolchain when just circt-opt is missing' do
        allow(task).to receive(:command_healthy?).with('circt-opt', 'circt-opt --version').and_return(false, true)
        expect(task).to receive(:install_arcilator)
        task.run
      end

      context 'when arcilator tools are missing' do
        before do
          stub_dependency_environment(task, firtool: false, arcilator: false, circt_verilog: false, llc: false)
          allow(task).to receive(:command_available?).with('firtool').and_return(false, true)
          allow(task).to receive(:command_available?).with('arcilator').and_return(false, true)
          allow(task).to receive(:command_available?).with('circt-verilog').and_return(false, true)
          allow(task).to receive(:command_available?).with('llc').and_return(false, true)
          allow(task).to receive(:command_healthy?).with('firtool', 'firtool --version').and_return(false, true)
          allow(task).to receive(:command_healthy?).with('arcilator', 'arcilator --version').and_return(false, true)
          allow(task).to receive(:command_healthy?).with('circt-verilog', 'circt-verilog --version').and_return(false, true)
          allow(task).to receive(:command_healthy?).with('llc', 'llc --version').and_return(false, true)
          allow(task).to receive(:command_output_first_line).with('firtool --version').and_return('firtool-1.62.0')
          allow(task).to receive(:install_arcilator)
        end

        it 'attempts to install missing arcilator tools' do
          task.run
          expect(task).to have_received(:install_arcilator)
        end

        it 'reports successful arcilator installation after install attempt' do
          expect { task.run }.to output(/arcilator tools installed successfully/).to_stdout
        end
      end
    end
  end

  describe '#check_status' do
    let(:task) { described_class.new(check: true) }

    it 'displays header' do
      expect { task.check_status }.to output(/Test Dependencies Status/).to_stdout
    end

    it 'shows ruby as installed' do
      expect { task.check_status }.to output(/\[OK\].*ruby/).to_stdout
    end

    it 'shows bundler status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/bundler/)
      # Bundler may or may not be in PATH depending on environment
      expect(output).to match(/\[(OK|MISSING)\]/)
    end

    it 'shows iverilog status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/iverilog/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows verilator status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/verilator/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows firtool status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/firtool/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows arcilator status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/arcilator/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows mlir-opt status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/mlir-opt/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows spirv-cross status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/spirv-cross/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows circt-verilog status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/circt-verilog/)
      expect(output).to match(/\[(OK|MISSING)\]/)
    end

    it 'shows ghdl status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/ghdl/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows ghdl-synth capability status' do
      output = capture_stdout { task.check_status }
      expect(output).to match(/ghdl-synth/)
      expect(output).to match(/\[(OK|OPTIONAL)\]/)
    end

    it 'shows the correct install command hint' do
      output = capture_stdout { task.check_status }
      expect(output).to include("bundle exec rake deps")
    end
  end

  describe '#check_gpu_status' do
    let(:task) { described_class.new(check_gpu: true) }

    it 'reports success when ArcToGPU prerequisites are ready' do
      allow(task).to receive(:arcilator_gpu_runner_status).and_return(
        ready: true,
        missing_tools: [],
        missing_capabilities: [],
        gpu_option_tokens: ['--arc-to-gpu']
      )

      output = capture_stdout { expect(task.check_gpu_status).to be(true) }
      expect(output).to include('ArcToGPU runner prerequisites are satisfied')
    end

    it 'raises in strict mode when ArcToGPU prerequisites are missing' do
      allow(task).to receive(:arcilator_gpu_runner_status).and_return(
        ready: false,
        missing_tools: ['spirv-cross'],
        missing_capabilities: ['ArcToGPU arcilator lowering flag'],
        gpu_option_tokens: []
      )

      expect { task.check_gpu_status(strict: true) }.to raise_error(/ArcToGPU toolchain check failed/)
    end
  end

  describe '#install' do
    let(:task) { described_class.new }

    before do
      stub_dependency_environment(task)
    end

    it 'displays installer header' do
      expect { task.install }.to output(/Test Dependencies Installer/).to_stdout
    end

    it 'detects platform' do
      expect { task.install }.to output(/Platform:/).to_stdout
    end

    it 'completes dependency check' do
      expect { task.install }.to output(/Dependency check complete/).to_stdout
    end
  end

  it 'detects an installed but incompatible CIRCT release before attempting compilation' do
    task = described_class.new
    allow(task).to receive(:command_available?).with('circt-opt').and_return(true)
    status = double(success?: true)
    allow(task).to receive(:run_command_with_timeout).with('circt-opt --version').and_return(
      ['CIRCT firtool-1.62.0', status], ["CIRCT #{described_class::CIRCT_RELEASE}-30-gb8898a3b4", status]
    )
    expect(task.send(:command_healthy?, 'circt-opt', 'circt-opt --version')).to be(false)
    expect(task.send(:command_healthy?, 'circt-opt', 'circt-opt --version')).to be(true)
  end

  describe 'private methods' do
    let(:task) { described_class.new }

    describe '#install_arcilator' do
      let(:asset) { 'circt-full-shared-linux-x64.tar.gz' }
      let(:url) { "https://github.com/llvm/circt/releases/download/firtool-1.143.0/#{asset}" }

      around do |example|
        original = ENV.to_h.slice('HOME', 'PATH', 'LD_LIBRARY_PATH')
        Dir.mktmpdir do |home|
          ENV['HOME'] = home
          example.run
        end
      ensure
        %w[HOME PATH LD_LIBRARY_PATH].each { |key| ENV[key] = original[key] }
      end

      before do
        allow(task).to receive(:host_arch).and_return(:x64)
        expect(task).to receive(:system).with('curl', any_args, url, '-o', anything) do |*args|
          File.write(args.last, 'test archive')
          true
        end
      end

      it 'installs the pinned CIRCT tools and matching LLVM binaries together' do
        tools = %w[firtool arcilator circt-verilog circt-opt llc mlir-opt circt-translate llvm-link lli]
        stub_const("#{described_class}::CIRCT_SHA256", { asset => Digest::SHA256.hexdigest('test archive') })
        expect(task).to receive(:system).with('tar', '-xzf', anything, '-C', anything) do |*args|
          root = File.join(args.last, 'circt-obfuscator-1.143.0')
          FileUtils.mkdir_p(File.join(root, 'bin'))
          FileUtils.mkdir_p(File.join(root, 'lib'))
          tools.each { |name| File.write(File.join(root, 'bin', name), name) }
          host = RHDL::Codegen::CIRCT::Host
          host::HEADERS.each do |header|
            file = File.join(root, 'include', header)
            FileUtils.mkdir_p(File.dirname(file))
            File.write(file, header)
          end
          host::LIBRARIES.each { |name| File.write(File.join(root, 'lib', "lib#{name}.so"), name) }
          true
        end

        task.send(:install_arcilator, :linux)
        bin = File.join(Dir.home, '.local', 'bin')
        expect(ENV['PATH'].split(File::PATH_SEPARATOR).first).to eq(bin)
        tools.each { |name| expect(File.executable?(File.join(bin, name))).to be(true) }
        expect(RHDL::Codegen::CIRCT::Host.missing_files(File.dirname(bin))).to be_empty
      end

      it 'rejects a mismatched archive before extraction' do
        expect(task).not_to receive(:system).with('tar', any_args)
        expect { task.send(:install_arcilator, :linux) }.to raise_error(/SHA256/)
      end
    end

    describe '#detect_platform' do
      it 'returns a symbol' do
        platform = task.send(:detect_platform)
        expect(platform).to be_a(Symbol)
      end

      it 'returns a known platform type' do
        platform = task.send(:detect_platform)
        expect([:linux, :macos, :windows, :unknown]).to include(platform)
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
