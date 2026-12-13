# frozen_string_literal: true

require 'spec_helper'
require 'rhdl/codegen/source/component_tree'

RSpec.describe RHDL::Codegen::Source::ComponentTree do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def emit(file, name, declarations = '')
    File.write(File.join(@dir, file), <<~RUBY)
      class #{name} < RHDL::Sim::Component
        #{declarations}
      end
    RUBY
  end

  it 'loads local children first, allows qualified library references and reads edits in the same directory' do
    emit('a.rb', 'Parent', "instance :invert, RHDL::HDL::BitwiseNot\n  instance :child, Child")
    versions = [8, 16].map do |width|
      emit('z.rb', 'Child', "input :a, width: #{width}")
      described_class.load(@dir)
    end
    ports = versions.map do |tree|
      instances = tree.const_get(:Parent, false)._instance_defs
      expect(instances.map { |inst| inst[:component_class] }).to eq([RHDL::HDL::BitwiseNot, tree.const_get(:Child, false)])
      instances.last[:component_class]._ports.first.width
    end
    expect(ports).to eq([8, 16])
  end

  it 'rejects missing children even if a same-named class was already loaded globally' do
    stub_const('ExternalChild', Class.new)
    emit('top.rb', 'Parent', 'instance :child, ExternalChild')
    expect { described_class.load(@dir) }.to raise_error(NameError, /Unknown component ExternalChild referenced by Parent/)
  end

  it 'rejects duplicate class definitions in different source files' do
    emit('a.rb', 'Duplicate')
    emit('b.rb', 'Duplicate')
    expect { described_class.load(@dir) }.to raise_error(ArgumentError, /Duplicate generated component Duplicate/)
  end

  it 'detects recursive instantiation before executing any declarations' do
    emit('a.rb', 'Foo', 'instance :b, Bar')
    emit('b.rb', 'Bar', 'instance :a, Foo')
    scope = Module.new
    expect { described_class.load(@dir, namespace: scope) }.to raise_error(TSort::Cyclic)
    expect(scope.constants(false)).to be_empty
  end
end
