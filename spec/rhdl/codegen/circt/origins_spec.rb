# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'

RSpec.describe 'CIRCT source origins' do
  let(:circt) { RHDL::Codegen::CIRCT }
  let(:pair) do
    <<~MLIR
      #one = loc("logic.sv":4:11)
      #two = loc("logic.sv":8:5)
      hw.module @Select(in %en: i1, in %a: i8, in %b: i8, out y: i8) {
        %out = comb.mux %en, %a, %b : i8 loc(fused[#one, #two])
        hw.output %out : i8
      }
      hw.module @Pair(in %s: i1, in %x: i8, in %z: i8, out left: i8, out right: i8) {
        %p = hw.instance "first" @Select(en: %s: i1, a: %x: i8, b: %z: i8) -> (y: i8)
        %q = hw.instance "second" @Select(en: %s: i1, a: %z: i8, b: %x: i8) -> (y: i8)
        hw.output %p, %q : i8, i8
      }
    MLIR
  end

  it 'retains all fused locations, both instance paths and stable operation IDs' do
    unit = circt::Design.from_mlir(pair)
    index = unit.debug_map
    expect(index.resolve('first__y').map { |s| [s.file, s.line, s.column] })
      .to eq([['logic.sv', 4, 11], ['logic.sv', 8, 5]])
    expect(index.resolve('second__y')).to eq(index.resolve('first__y'))
    expect(index.resolve('left')).to eq(index.resolve('first__y'))
    expect(index.resolve('unknown')).to be_empty
    expect(index.to_h.fetch('version')).to eq(1)
    expect(index.to_h.fetch('operations').keys).to include('Select/0', 'Pair/0')
    expect(index.to_h.fetch('signals').keys).to include('first__y', 'second__y')
    expect(circt::Design.from_mlir(unit.bytecode).debug_map.resolve('second__y')).to eq(index.resolve('first__y'))
  end

  it 'maps a renamed child output without overwriting top ports or their existing suffixes' do
    text = pair.sub('in %s: i1', 'in %first__y: i8, in %first__y_2: i8, in %s: i1')
    unit = circt::Design.from_mlir(text)
    names = unit.flat.nets.map { |net| net.name.to_s }
    expect(names).to include('first__y_3', 'second__y')
    expect(names).not_to include('first__y', 'first__y_2')
    expect(unit.debug_map.resolve('first__y')).to be_empty
    expect(unit.debug_map.resolve('first__y_2')).to be_empty
    expect(unit.debug_map.resolve('first__y_3').map(&:file)).to eq(%w[logic.sv logic.sv])
    expect(unit.debug_map.resolve('first__y_3')).to eq(unit.debug_map.resolve('left'))
  end

  it 'keeps location metadata on terminators out of the physical signal namespace' do
    %w[first__y rhdl.first__y].each do |name|
      annotated = pair.sub('hw.output %p, %q : i8, i8', 'hw.output %p, %q : i8, i8 loc("' + name + '"("unrelated.sv":55:2))')
      unit = circt::Design.from_mlir(annotated)
      [unit, circt::Design.from_mlir(unit.bytecode)].each do |design|
        expect(design.flat.nets.map(&:name)).to include('first__y')
        expect(design.debug_map.resolve('first__y').map(&:file)).to eq(%w[logic.sv logic.sv])
        origins = design.debug_map.to_h.fetch('operations').fetch('Pair/2').fetch('origins')
        expect(origins.first.fetch('file')).to eq('unrelated.sv')
      end
    end
  end

  it 'distinguishes a local wire from the input that shares its display name' do
    unit = circt::Design.from_mlir(<<~MLIR)
      hw.module @Top(in %a : i8, in %d : i8, out y : i8) {
        %w = hw.wire %d name "a" : i8 loc("alias.sv":15:9)
        hw.output %w : i8
      }
    MLIR
    expect(unit.flat.nets.map(&:name)).to include('a_2')
    expect(unit.debug_map.resolve('a')).to be_empty
    expect(unit.debug_map.resolve('a_2').map(&:file)).to eq(['alias.sv'])
    expect(unit.debug_map.resolve('a_2')).to eq(unit.debug_map.resolve('y'))
  end

  it 'follows an input through an identity child back to the original driver' do
    unit = circt::Design.from_mlir(<<~MLIR)
      hw.module @Pass(in %a : i8, out y : i8) {
        hw.output %a : i8
      }
      hw.module @Top(in %d : i8, out y : i8) {
        %child = hw.instance "u" @Pass(a: %drive : i8) -> (y: i8)
        %drive = hw.wire %d name "driver" : i8 loc("driver.sv":3:4)
        hw.output %child : i8
      }
    MLIR
    %w[driver u__a u__y y].each do |signal|
      expect(unit.debug_map.resolve(signal).map(&:file)).to eq(['driver.sv'])
    end
  end

  it 'keeps a generated clock from claiming an explicit data wire' do
    unit = circt::Design.from_mlir(<<~MLIR)
      hw.module @Top(in %clk : !seq.clock, in %d : i8, out edge : i1, out data : i8) {
        %fall = seq.clock_inv %clk
        %bit = seq.from_clock %fall
        %wire = hw.wire %d name "inverted_clock_2" : i8 loc("data.sv":1:1)
        hw.output %bit, %wire : i1, i8
      }
    MLIR
    expect(unit.flat.nets.to_h { |net| [net.name, net.width] })
      .to include('inverted_clock_2' => 8, 'inverted_clock_2_2' => 1)
    expect(unit.debug_map.resolve('inverted_clock_2').map(&:file)).to eq(['data.sv'])
    expect(unit.debug_map.resolve('inverted_clock_2_2')).to be_empty
  end

  it 'carries source files and verified hints with direct MLIR and bytecode' do
    Dir.mktmpdir do |root|
      source = File.join(root, 'logic.sv')
      File.write(source, 'assign selected_word = en ? a : b;')
      compiler = circt::Compiler.new
      design = compiler.compile(pair.gsub('logic.sv', source), frontend: :mlir, top: 'Select',
                                files: [source], provenance: { emitter: 'custom' })
      expect(design.provenance).to eq('emitter' => 'custom')
      map = design.debug_map.to_h.merge('hints' => [{ 'operation' => 'Select/0', 'name' => 'selected_word' }])
      expect(map.fetch('files').fetch(source)).to eq(Digest::SHA256.file(source).hexdigest)
      expect(map.fetch('fingerprint')).to eq(Digest::SHA256.hexdigest(design.bytecode))
      regenerate = lambda do
        copy = compiler.compile(design.bytecode, frontend: :mlir, top: 'Select', files: [source], hints: map)
        expect(copy.bytecode).to eq(design.bytecode)
        expect(copy.debug_map.to_h.fetch('fingerprint')).to eq(map.fetch('fingerprint'))
        circt::Raise.to_sources(copy, strict: true).sources.fetch('Select')
      end
      expect(regenerate.call).to include('selected_word')
      File.write(source, 'assign other_word = en ? b : a;')
      expect(regenerate.call).not_to include('selected_word')
    end
  end

  it 'uses names only for exact operation matches and ignores stale, unsafe and conflicting hints' do
    unit = circt::Design.from_mlir(pair, top: 'Select')
    map = JSON.parse(JSON.generate(unit.debug_map.to_h))
    map['hints'] = [{ 'operation' => 'Select/0', 'name' => 'selected_word' }]
    sources = lambda do |hints|
      design = circt::Design.from_mlir(pair, top: 'Select', hints: hints)
      raised = circt::Raise.to_sources(design, strict: true)
      expect(raised).to be_success
      raised.sources.fetch('Select')
    end
    plain = sources.call(nil)
    expect(sources.call(map)).to include('selected_word')
    expect(sources.call(map.merge('fingerprint' => 'stale'))).to eq(plain)
    expect(sources.call(map.merge('hints' => [*map['hints'], { 'operation' => 'Select/0', 'name' => 'other' }]))).to eq(plain)
    expect(sources.call(map.merge('hints' => [{ 'operation' => 'Select/0', 'name' => 'raise "unsafe"' }]))).to eq(plain)
    map.fetch('operations').fetch('Select/0')['operands'].reverse!
    expect(sources.call(map)).to eq(plain)
  end

  it 'retains the user-facing state and internal probes after a bytecode round trip' do
    component = Class.new(RHDL::Sim::SequentialComponent) do
      include RHDL::DSL::Behavior
      include RHDL::DSL::Sequential
      input :clk
      input :d, width: 8
      output :q, width: 8
      wire :count, width: 8
      wire :incremented, width: 8
      behavior do
        incremented <= d + 1
        q <= count
      end
      sequential clock: :clk do
        count <= incremented
      end
    end
    stub_const('LocationRegister', component)
    unit = circt::Design.from_mlir(component.to_circt_design(fresh: true).bytecode)
    require 'rhdl/codegen/circt/typed_view'
    model = circt::TypedView.lower(unit)
    expect((model.nets + model.regs).map { |n| n.name.to_s }).to include('count', 'incremented'), unit.mlir
  end

  it 'relocates a raised Ruby tree without changing MLIR or losing file digests' do
    require 'rhdl/codegen/source/component_tree'
    body = <<~RUBY
      class Cell < RHDL::Sim::Component
        include RHDL::DSL::Behavior
        input :a, width: 8
        output :y, width: 8
        behavior { y <= a ^ 3 }
      end
    RUBY
    export = lambda do |dir|
      FileUtils.mkdir_p(File.join(dir, 'units'))
      File.write(File.join(dir, 'units/cell.rb'), body)
      namespace = RHDL::Codegen::Source::ComponentTree.load(dir)
      namespace.const_get(:Cell).to_circt_design(top_name: 'cell', fresh: true)
    end
    # Build once in the project and once in an unrelated checkout.
    Dir.mktmpdir('origins-', Dir.pwd) do |inside|
      Dir.mktmpdir('origins-') do |outside|
        first, second = [inside, outside].map(&export)
        expect(first.mlir).to eq(second.mlir)
        expect(first.fingerprint).to eq(second.fingerprint)
        expect(first.debug_map.resolve('y').map(&:file)).to include('units/cell.rb')
        expect(first.debug_map.to_h.fetch('files').fetch('units/cell.rb')).to eq(Digest::SHA256.hexdigest(body))
      end
    end
  end

  it 'links generated operations to Ruby assignments and a digest of their source file' do
    component = Class.new(RHDL::Sim::Component) do
      include RHDL::DSL::Behavior
      input :a, width: 8
      output :y, width: 8
      behavior do
        y <= a ^ 3
      end
    end
    stub_const('LocationExample', component)
    unit = component.to_circt_design(fresh: true)
    origin = unit.debug_map.resolve('y').find { |o| o.file.end_with?('origins_spec.rb') }
    expect(origin).not_to be_nil, unit.mlir
    expect(File.readlines(__FILE__).fetch(origin.line - 1)).to include('y <= a ^ 3')
    expect(unit.debug_map.to_h.fetch('files').fetch(origin.file)).to eq(Digest::SHA256.file(__FILE__).hexdigest)
    expect(unit.source_map.values).to eq([:generated])
  end
end
