# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'SPARC64 LSU qctl1 request wiring', timeout: 480 do
  include Sparc64UnitSupport::RuntimeImportRequirements

  let(:component) { imported_component('lsu_qctl1') }
  let(:instances) { component._instance_defs.to_h { |inst| [inst[:name], inst] } }
  let(:nodes) { component.to_circt_nodes }
  let(:inputs) { typed_instance_inputs(nodes) }
  let(:drivers) { nodes.assigns.to_h { |assign| [assign.target.to_sym, assign.expr] } }

  def buffer_pins(name)
    instance = instances.fetch(name)
    buffer = instance.fetch(:component_class).new
    [0, 1].each do |value|
      buffer.set_input(:a, value)
      buffer.propagate
      expect(buffer.get_output(:z)).to eq(value)
    end
    instance.fetch(:connections)
  end

  it 'routes the registered PCX request bits and atom flag through their buffers' do
    atom = buffer_pins(:UZfix_spc_pcx_atom_pq_buf1)
    expect(atom.fetch(:a)).to eq(instances.fetch(:ff_spc_pcx_atom_pq)[:connections].fetch(:q))
    expect(drivers.fetch(:spc_pcx_atom_pq).name.to_sym).to eq(atom.fetch(:z))

    request = instances.fetch(:rq_stgpq)[:connections].fetch(:q)
    bits = drivers.fetch(:spc_pcx_req_pq).parts.reverse
    expect(bits.size).to eq(5)
    bits.each_with_index do |bit, index|
      output = :"UZfix_spc_pcx_req_pq#{index}_buf1"
      internal = :"UZsize_spc_pcx_req_pq#{index}_buf2"
      expect(bit.name.to_sym).to eq(buffer_pins(output).fetch(:z))
      buffer_pins(internal)
      [output, internal].each do |name|
        slice = inputs.fetch(name).fetch(:a)
        expect(slice.base.name.to_sym).to eq(request)
        expect(slice.range).to eq(index..index)
      end
    end
  end
end
