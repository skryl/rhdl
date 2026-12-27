# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../../lib/rhdl/cli/tasks/utilities/web_riscv_arcilator_build'

RSpec.describe RHDL::CLI::Tasks::WebRiscvArcilatorBuild do
  it 'finds the top and its PC register in a hierarchical Arcilator state file' do
    signals = described_class::REQUIRED_SIGNALS.map.with_index do |name, index|
      { name: name, offset: index * 4, numBits: 32 }
    end
    state = [
      { name: 'riscv_program_counter', numStateBytes: 12, states: [] },
      { name: 'riscv_cpu', numStateBytes: 256,
        states: signals + [{ name: 'pc_reg/pc_q', offset: 124, numBits: 32 }] }
    ]
    allow(File).to receive(:read).with(described_class::STATE_FILE).and_return(JSON.generate(state))
    layout = described_class.parse_state_json
    expect(layout[:state_size]).to eq(256)
    expect(described_class.required_offset_defines(layout[:offsets])).to include('#define OFF_PC_REG__PC 124')
  end
end
