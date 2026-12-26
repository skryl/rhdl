# frozen_string_literal: true

RSpec.shared_context 'compiled Game Boy board' do
  # Build once outside the per-instruction timeout. A failed build must
  # surface here, and each example needs a new simulator and its own RAM.
  before(:context) do
    require_relative '../../examples/gameboy/utilities/runners/ir_runner'
    RHDL::Examples::GameBoy::IrRunner.new(backend: :compile).close
  end

  before { @runner = RHDL::Examples::GameBoy::IrRunner.new(backend: :compile) }
  after { @runner&.close }
end
