# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../examples/riscv/hdl/register_file'

RSpec.describe 'RISC-V register file in a hierarchy' do
  # RegisterFile declares a memory for synthesis but has its own Ruby
  # storage, including the register API used by the CPU debugger.
  let(:wrapper) do
    Class.new(RHDL::HDL::Component) do
      attr_reader :rf

      input :clk
      input :we
      input :addr, width: 5
      input :data, width: 32
      output :q, width: 32

      instance :rf, RHDL::Examples::RISCV::RegisterFile
      port :clk => [:rf, :clk]
      port :we => [:rf, :rd_we]
      port :addr => [[:rf, :rd_addr], [:rf, :rs1_addr]]
      port :data => [:rf, :rd_data]
      port [:rf, :rs1_data] => :q
    end
  end

  it 'uses the custom register storage for both a clocked write and a debugger write' do
    top = wrapper.new('top')
    rf = top.rf
    top.set_input(:addr, 1)
    top.set_input(:data, 0x1234)
    top.set_input(:we, 1)
    top.propagate
    expect(top.get_output(:q)).to eq(0)
    top.set_input(:clk, 1)
    top.propagate
    expect(rf.read_reg(1)).to eq(0x1234)
    expect(top.get_output(:q)).to eq(0x1234)

    top.set_input(:we, 0)
    rf.write_reg(1, 0xcafe)
    top.propagate
    expect(top.get_output(:q)).to eq(0xcafe)
    top.set_input(:addr, 0)
    top.propagate
    expect(top.get_output(:q)).to eq(0)
  end
end
