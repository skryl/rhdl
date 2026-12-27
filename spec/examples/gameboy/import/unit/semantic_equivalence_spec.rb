# frozen_string_literal: true

require 'spec_helper'

require_relative 'support'

RSpec.describe 'GameBoy import per-component semantic equivalence', slow: true do
  include_context 'gameboy import unit fixture'
  include GameBoyImportUnitSupport

  let(:fixture) { gameboy_import_fixture }
  let(:provenance_by_module) { gameboy_module_provenance_by_name }
  let(:expected_module_names) { fixture[:report].fetch('modules').map { |entry| entry.fetch('name') }.sort }

  it 'matches the expected imported module inventory on a fresh strict import' do
    expect(expected_module_names).to include(fixture[:report].fetch('top'))
    expect(fixture[:modules_by_name].keys.sort).to eq(expected_module_names)
    expect(provenance_by_module.keys.sort).to eq(imported_component_names(fixture))
  end

  it 'preserves staged closure semantics through raised RHDL', timeout: 240 do
    top = fixture[:report].fetch('top')
    component = fixture[:raise_component_result].components.fetch(top)
    raised = module_signatures_from_mlir(component.to_mlir_hierarchy(top_name: top, fresh: true))
    expect(raised.keys.sort).to eq(expected_module_names)
    each_imported_component(fixture) do |module_name|
      provenance = provenance_by_module.fetch(module_name)
      expect(provenance.fetch('verilog_module_name')).to eq(module_name)
      expect(File.file?(provenance.fetch('staged_verilog_path'))).to be(true)
      expect(File.file?(provenance.fetch('raised_rhdl_path'))).to be(true)

      staged = fixture[:modules_by_name].fetch(module_name)
      expect(raised.fetch(module_name)).to eq(semantic_signature_for_module(staged))
    end
  end
end
