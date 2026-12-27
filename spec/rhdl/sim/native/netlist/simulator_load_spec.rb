# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe RHDL::Sim::Native::Netlist do
  describe '.sim_backend_available?' do
    it 'returns false when the library path is nil' do
      expect(described_class.sim_backend_available?(nil)).to be(false)
    end

    it 'checks installed symbols without booting the application again' do
      path = described_class::INTERPRETER_LIB_PATH
      skip 'Run rake native:build to install the netlist interpreter' unless File.file?(path)

      Dir.mktmpdir('netlist_probe') do |dir|
        previous = ENV['RUBYOPT']
        hook = File.join(dir, 'boot.rb')
        marker = File.join(dir, 'booted')
        File.write(hook, "File.write(#{marker.inspect}, 'loaded')\nputs 'starting application'\n")
        ENV['RUBYOPT'] = "-r#{hook}"
        expect(described_class.sim_backend_available?(path)).to be(true)
        expect(File.exist?(marker)).to be(false)
      ensure
        ENV['RUBYOPT'] = previous
      end
    end
  end

  describe 'backend availability constants' do
    it 'exposes boolean availability flags even when native libraries are missing' do
      expect([true, false]).to include(described_class::INTERPRETER_AVAILABLE)
      expect([true, false]).to include(described_class::JIT_AVAILABLE)
      expect([true, false]).to include(described_class::COMPILER_AVAILABLE)
    end

    it 'keeps expected library paths available for missing-library diagnostics' do
      expect(described_class::INTERPRETER_LIB_PATH).to be_a(String)
      expect(described_class::JIT_LIB_PATH).to be_a(String)
      expect(described_class::COMPILER_LIB_PATH).to be_a(String)
    end
  end
end

RSpec.describe RHDL::Sim::Native::Netlist::Simulator do
  let(:netlist) { RHDL::Sim::Native::Netlist }
  let(:compiler) { instance_double(netlist::Compiler, close: nil) }
  let(:jit) { instance_double(netlist::Jit, close: nil) }

  before do
    configs = described_class::BACKEND_CONFIGS.transform_values { |config| config.merge(available: true) }
    stub_const("#{described_class}::BACKEND_CONFIGS", configs)
    allow(netlist::Compiler).to receive(:new).and_return(compiler)
    allow(netlist::Jit).to receive(:new).and_return(jit)
  end

  it 'preserves the actual error from an installed compiler and frees the failed instance' do
    allow(compiler).to receive(:compile).and_raise(RuntimeError, 'rustc failed')
    expect { described_class.new('{}', backend: :compile) }.to raise_error(RuntimeError, 'rustc failed')
    expect(compiler).to have_received(:close).once
    expect(netlist::Jit).not_to have_received(:new)
  end

  it 'propagates cancellation while selecting an automatic backend' do
    allow(compiler).to receive(:compile).and_raise(Timeout::Error, 'cancelled')
    expect { described_class.new('{}', backend: :auto) }.to raise_error(Timeout::Error, 'cancelled')
    expect(compiler).to have_received(:close).once
    expect(netlist::Jit).not_to have_received(:new)
  end

  it 'preserves the final initialization error when all installed backends fail' do
    allow(compiler).to receive(:compile).and_raise(RuntimeError, 'rustc failed')
    allow(netlist::Jit).to receive(:new).and_raise(RuntimeError, 'jit failed')
    allow(netlist::Interpreter).to receive(:new).and_raise(ArgumentError, 'invalid gates')
    expect { described_class.new('{}', backend: :auto) }.to raise_error(ArgumentError, 'invalid gates')
  end

  it 'retains the build hint when the requested library is missing' do
    described_class::BACKEND_CONFIGS[:compiler][:available] = false
    expect { described_class.new('{}', backend: :compile) }.to raise_error(LoadError, /rake native:build/)
    expect(netlist::Compiler).not_to have_received(:new)
  end

  it 'still tries the JIT in automatic mode after a build error' do
    allow(compiler).to receive(:compile).and_raise(RuntimeError, 'rustc failed')
    sim = described_class.new('{}', backend: :auto)
    expect(sim.backend).to eq(:jit)
    expect(compiler).to have_received(:close).once
  ensure
    sim&.close
  end
end
