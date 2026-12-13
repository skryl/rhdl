# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'tmpdir'
require 'rbconfig'

RSpec.describe 'rhdl export executable', timeout: 60 do
  it 'exports a Counter with the default tool from the pinned release' do
    Dir.mktmpdir do |dir|
      out, err, status = Open3.capture3(RbConfig.ruby, '-Ilib', 'exe/rhdl', 'export',
                                      '--lang', 'verilog', '--out', dir, 'RHDL::HDL::Counter')
      expect(status.success?).to be(true), (out + err)
      expect(File.read(File.join(dir, 'counter.v'))).to include('module counter')
    end
  end

  it 'returns a failure if components fail in a batch' do
    Dir.mktmpdir do |dir|
      # Set the output path explicitly to keep this test independent of the checkout.
      script = <<~'RB'
        require 'rhdl/cli/config'
        RHDL::CLI::Config.instance_variable_set(:@verilog_dir, ARGV.shift)
        load 'exe/rhdl'
      RB
      out, err, status = Open3.capture3(RbConfig.ruby, '-Ilib', '-e', script, dir,
                                       'export', '--all', '--scope', 'lib', '--tool', File.join(dir, 'absent'))
      expect(status.success?).to be(false)
      expect(out + err).to include('Exported 0 components', 'failed')
    end
  end
end
