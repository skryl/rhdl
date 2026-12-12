# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'rhdl/cli/tasks/utilities/web_compiler_build'

RSpec.describe RHDL::CLI::Tasks::WebCompilerBuild do
  it 'isolates generated designs and discards temporary source on a failed build' do
    Dir.mktmpdir do |dir|
      input = File.join(dir, 'input.json')
      output = File.join(dir, 'output.wasm')
      File.write(output, 'previous')
      generated = nil
      expect(described_class).to receive(:system).ordered do |*args, chdir:|
        expect(chdir).to eq(dir)
        expect(args).to include('aot_codegen', input)
        generated = args.last
        expect(generated).not_to start_with(File.join(dir, 'src'))
        File.write(generated, 'one design')
        true
      end
      expect(described_class).to receive(:system).ordered do |environment, *args, chdir:|
        expect(chdir).to eq(dir)
        expect(environment.fetch('RHDL_AOT_SOURCE')).to eq(generated)
        expect(args).to include('--locked', '--lib', 'aot')
        false
      end
      expect do
        described_class.build(compiler_dir: dir, ir_path: input, destination: output)
      end.to raise_error(/build failed/)
      expect(File).not_to exist(generated)
      expect(File.read(output)).to eq('previous')
    end
  end
end
