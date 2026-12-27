# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require_relative '../../../../examples/sparc64/utilities/integration/toolchain'

RSpec.describe RHDL::Examples::SPARC64::Integration::Toolchain do
  around do |example|
    Dir.mktmpdir('sparc-tools') do |dir|
      @bin_dirs = %w[circt llvm].map { |name| File.join(dir, name) }
      @bin_dirs.each { |bin| Dir.mkdir(bin) }
      original = ENV['PATH']
      begin
        ENV['PATH'] = @bin_dirs.join(File::PATH_SEPARATOR)
        example.run
      ensure
        ENV['PATH'] = original
      end
    end
  end

  def install_tool(dir, name, body)
    path = File.join(dir, name)
    File.write(path, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, path)
    path
  end

  it 'finds a SPARCV9 assembler behind a host-only CIRCT llvm-mc' do
    first = install_tool(@bin_dirs.first, 'llvm-mc', 'exit 1')
    assembler = install_tool(@bin_dirs.last, 'llvm-mc', <<~'SH')
      case "$*" in
        *-triple=sparcv9-unknown-none-elf*-filetype=obj*) exit 0 ;;
        *) exit 1 ;;
      esac
    SH

    expect(described_class.which('llvm-mc')).to eq(first)
    expect(described_class.llvm_mc).to eq(assembler)
  end

  it 'reports the missing target when only host-only assemblers are installed' do
    install_tool(@bin_dirs.first, 'llvm-mc', 'exit 1')
    expect { described_class.llvm_mc }.to raise_error(RuntimeError, /llvm-mc.*SPARCV9.*PATH/i)
  end

  it 'keeps PATH precedence for usable assemblers and other tools' do
    tools = @bin_dirs.map do |dir|
      [install_tool(dir, 'llvm-mc', 'exit 0'), install_tool(dir, 'firtool', 'exit 0')]
    end
    expect([described_class.llvm_mc, described_class.firtool]).to eq(tools.first)
  end
end
