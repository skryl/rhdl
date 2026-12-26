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
