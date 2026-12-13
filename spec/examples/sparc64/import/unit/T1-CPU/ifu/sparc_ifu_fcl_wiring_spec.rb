# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'SPARC64 IFU fcl primitive wiring', timeout: 480 do
  include Sparc64UnitSupport::RuntimeImportRequirements

  let(:instances) do
    imported_component('sparc_ifu_fcl')._instance_defs.to_h { |inst| [inst[:name], inst] }
  end

  def pins(name)
    instances.fetch(name).fetch(:connections)
  end

  it 'routes fetch and branch control through the buffer and mux chains' do
    expect(pins(:UZsize_swbuf).fetch(:a)).to eq(:dtu_fcl_ntr_s)
    expect(pins(:UZsize_tmne30).fetch(:a)).to eq(pins(:UZsize_tmne10).fetch(:z))
    expect(pins(:UZsize_bcmux)).to include(d0: :dcl_fcl_bcregz0_e, d1: :dcl_fcl_bcregz1_e, s: :exu_ifu_regz_e)
    expect(pins(:UZsize_bcinv).fetch(:a)).to eq(pins(:UZsize_bcmux).fetch(:z))
    expect(pins(:UZfix_ntfmux0).fetch(:d0)).to eq(pins(:UZsize_tfncr0).fetch(:z))
    expect(pins(:UZfix_ntfmux0).fetch(:s)).to eq(pins(:UZsize_swbuf).fetch(:z))
    expect(pins(:UZsize_ntfin_buf0).fetch(:a)).to eq(pins(:UZfix_ntfmux0).fetch(:z))

    # Check the imported drivers, including both values of their data inputs.
    [0, 1].each do |bit|
      buffer = instances.fetch(:UZsize_swbuf).fetch(:component_class).new
      buffer.set_input(:a, bit)
      buffer.propagate
      expect(buffer.get_output(:z)).to eq(bit)

      %i[UZsize_bcmux UZfix_ntfmux0].each do |name|
        mux = instances.fetch(name).fetch(:component_class).new
        mux.set_input(:d0, 0)
        mux.set_input(:d1, 1)
        mux.set_input(:s, bit)
        mux.propagate
        expect(mux.get_output(:z)).to eq(1 - bit)
      end
    end
  end
end
