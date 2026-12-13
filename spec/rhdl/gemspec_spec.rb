# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'RHDL gem file list' do
  let(:root) { File.expand_path('../..', __dir__) }

  it 'includes the library and example assets without vendoring submodules or generated builds' do
    files = Gem::Specification.load(File.join(root, 'rhdl.gemspec')).files
    expect(files).to include('exe/rhdl', 'lib/rhdl.rb', 'examples/gameboy/bin/gameboy')
    expect(files.grep(%r{\Aexamples/[^/]+/(?:reference|software/linux)/})).to be_empty
    expect(files.grep(%r{/target/})).to be_empty
  end
end
