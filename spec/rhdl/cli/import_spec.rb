# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'
require 'tmpdir'

RSpec.describe 'rhdl import command' do
  let(:project_root) { File.expand_path('../../..', __dir__) }
  let(:cli_path) { File.join(project_root, 'exe/rhdl') }

  def run_cli(*args)
    Open3.capture3(RbConfig.ruby, '-Ilib', cli_path, *args, chdir: project_root)
  end

  it 'shows mixed mode and manifest options in import help' do
    stdout, stderr, status = run_cli('import', '--help')

    expect(status.success?).to be(true)
    expect(stderr).not_to include('Unknown command')
    expect(stdout).to include('Import mode: verilog, mixed, or circt')
    expect(stdout).to include('--manifest FILE')
    expect(stdout).to include('Mixed mode')
  end

  [%w[--tool circt-verilog], %w[--tool=circt-verilog], %w[--arc-remove-llhd]].each do |args|
    it "rejects the retired import option #{args.first} without a backtrace" do
      _stdout, stderr, status = run_cli('import', *args, '--help')
      expect(status).not_to be_success
      expect(stderr).to include('invalid option', args.first.split('=').first)
      expect(stderr.lines.length).to eq(1)
    end
  end

  it 'forwards repeated --tool-arg switches in both accepted forms to circt-verilog' do
    Dir.mktmpdir do |dir|
      source = File.join(dir, 'example.v')
      File.write(source, 'module example(input [`LAST:0] a, output [`LAST:0] y); assign y = a ^ `MASK; endmodule')
      _stdout, stderr, status = run_cli('import', '--mode', 'verilog', '--no-raise', '--top', 'example',
                                         '--input', source, '--out', dir,
                                         '--tool-arg=-DLAST=4', '--tool-arg', '-DMASK=1')
      expect(status.success?).to be(true), stderr
      expect(File.read(File.join(dir, 'example.core.mlir'))).to include('hw.module @example', 'i5', 'comb.xor')
    end
  end
end
