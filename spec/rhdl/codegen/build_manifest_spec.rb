# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'rhdl/codegen/build_manifest'

RSpec.describe RHDL::Codegen::BuildManifest do
  around do |example|
    Dir.mktmpdir do |dir|
      @input = File.join(dir, 'chip.mlir')
      @library = File.join(dir, 'chip.so')
      @state = File.join(dir, 'chip.state.json')
      File.write(@input, 'initial')
      example.run
    end
  end

  def build(top: 'chip', tools: [], input_names: {}, &block)
    described_class.build(inputs: [@input], outputs: [@library, @state], options: { top: top },
                          tools: tools, input_names: input_names) do
      File.write(@library, File.read(@input))
      File.write(@state, '[]')
      block&.call
    end
  end

  it 'compares source contents independently of timestamps' do
    expect(build).to be(true)
    old = File.mtime(@input)
    File.utime(old + 30, old + 30, @input)
    expect(build).to be(false)
    File.write(@input, 'changed')
    File.utime(old, old, @input)
    expect(build).to be(true)
    expect(File.read(@library)).to eq('changed')
  end

  it 'reuses identical generated inputs across workspaces only under an explicit logical name' do
    original = @input
    expect(build).to be(true)
    Dir.mktmpdir do |workspace|
      @input = File.join(workspace, File.basename(original))
      FileUtils.cp(original, @input)
      expect(build).to be(true)
      expect(build(input_names: { @input => 'ao486.mlir' })).to be(true)
    end

    @input = original
    names = { original => 'ao486.mlir' }
    expect(build(input_names: names)).to be(false)
    File.write(@input, 'changed')
    expect(build(input_names: names)).to be(true)
    expect { build(top: 'other', input_names: names) { File.write(@input, 'race') } }.to raise_error(/inputs changed/)
  end

  it 'checks the selected top and the actual compiler version' do
    expect(build).to be(true)
    expect(build(top: 'other')).to be(true)
    tool = File.join(File.dirname(@input), 'compiler')
    File.write(tool, "#!/bin/sh\necho 1\n")
    File.chmod(0o755, tool)
    expect(build(tools: [tool])).to be(true)
    expect(build(tools: [tool])).to be(false)
    File.write(tool, "#!/bin/sh\necho 2\n")
    expect(build(tools: [tool])).to be(true)
  end

  it 'verifies each output and recovers from missing or malformed receipts' do
    build
    [@library, @state, "#{@library}.build.json"].each do |path|
      File.write(path, 'wrong')
      expect(build).to be(true)
      File.unlink(path)
      expect(build).to be(true)
      expect(build).to be(false)
    end
  end

  it 'never certifies an unsuccessful or inconsistent build' do
    build
    expect { build(top: 'other') { raise 'compiler error' } }.to raise_error('compiler error')
    expect(build).to be(true)
    expect { build(top: 'other') { File.write(@input, 'race') } }.to raise_error(/inputs changed/)
    expect { build { File.unlink(@state) } }.to raise_error(/Missing or invalid build output/)
    expect(build).to be(true)
  end

  it 'rechecks under the lock so concurrent readers compile once' do
    results = Array.new(4) { Thread.new { build { Thread.pass } } }.map(&:value)
    expect(results.count(true)).to eq(1)
    expect(results.count(false)).to eq(3)
  end
end
