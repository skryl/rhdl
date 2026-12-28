# frozen_string_literal: true

require 'spec_helper'
require 'rhdl'
require 'rhdl/codegen'

RSpec.describe RHDL::Codegen::Schematic do
  def components(bundle)
    bundle.fetch(:components).to_h { |entry| [entry.fetch(:path), entry.fetch(:schematic)] }
  end

  def live_names(schematic)
    schematic.fetch(:nets).to_h { |net| [net.fetch(:name), net[:live_name]] }
  end

  it 'binds child pins, wires and operands to the physical signal despite a conflicting parent port' do
    design = RHDL::Codegen::CIRCT::Design.from_mlir(<<~MLIR)
      hw.module @Pass(in %a : i8, out y : i8) {
        hw.output %a : i8
      }
      hw.module @Top(in %u__a : i8, in %u__y : i8, in %u__y_2 : i8, in %d : i8, out result : i8) {
        %child = hw.instance "u" @Pass(a: %d : i8) -> (y: i8)
        %v = comb.xor %u__y, %child : i8
        hw.output %v : i8
      }
    MLIR
    scopes = components(described_class.bundle(design: design))
    top = scopes.fetch('top')
    expect(live_names(top)).to include(
      'u__a' => 'u__a', 'u__y' => 'u__y', 'u__y_2' => 'u__y_2',
      'u.a' => 'u__a_2', 'u.y' => 'u__y_3'
    )
    expect(live_names(scopes.fetch('u'))).to include('a' => 'u__a_2', 'y' => 'u__y_3')
    wires = top.fetch(:wires).select { |wire| wire[:signal] == 'u.y' }
    expect(wires.map { |wire| wire[:kind] }).to contain_exactly('child_port', 'assign_source')
    expect(wires.map { |wire| wire[:live_name] }.uniq).to eq(['u__y_3'])
    child = top.fetch(:symbols).find { |symbol| symbol[:component_path] == 'u' }
    pins = top.fetch(:pins).select { |pin| pin[:symbol_id] == child.fetch(:id) }
    expect(pins.to_h { |pin| [pin[:name], pin[:live_name]] }).to eq('a' => 'u__a_2', 'y' => 'u__y_3')
    ids = top.fetch(:nets).map { |net| net.fetch(:id) }
    expect(ids).to eq(ids.uniq)
  end

  it 'keeps sibling and nested instances distinct with a precomputed hierarchy and flat view' do
    design = RHDL::Codegen::CIRCT::Design.from_mlir(<<~MLIR)
      hw.module @Cell(in %a : i8, out y : i8) {
        hw.output %a : i8
      }
      hw.module @Layer(in %a : i8, out y : i8) {
        %q = hw.instance "v" @Cell(a: %a : i8) -> (y: i8)
        hw.output %q : i8
      }
      hw.module @Top(in %a : i8, in %b : i8, out left : i8, out right : i8) {
        %l = hw.instance "u" @Layer(a: %a : i8) -> (y: i8)
        %r = hw.instance "u__v" @Cell(a: %b : i8) -> (y: i8)
        hw.output %l, %r : i8, i8
      }
    MLIR
    hierarchy = described_class.hierarchical_ir_hash(design: design)
    scopes = components(described_class.bundle(design: design, hierarchy: hierarchy, sim_ir: design.flat))
    expect(live_names(scopes.fetch('u.v')).fetch('y')).to eq('u__v__y')
    expect(live_names(scopes.fetch('u__v')).fetch('y')).to eq('u__v__y_2')
    expect(live_names(scopes.fetch('top'))).to include('u.y' => 'u__y', 'u__v.y' => 'u__v__y_2')
    expect(live_names(scopes.fetch('u')).fetch('v.y')).to eq('u__v__y')
  end
end
