# frozen_string_literal: true

RSpec.shared_context 'compiled Game Boy board' do |backend = :compile|
  # Build once outside the per-instruction timeout. A failed build must
  # surface here, and each example needs a new simulator and its own RAM.
  before(:context) do
    require_relative '../../examples/gameboy/utilities/runners/ir_runner'
    compiled = RHDL::Examples::GameBoy::IrRunner.new(backend: backend)
    @board_ir_json = compiled.ir_json.freeze
  ensure
    compiled&.close
  end

  before do
    @runner = RHDL::Examples::GameBoy::IrRunner.new(backend: backend, ir_json: @board_ir_json)
  end

  after { @runner&.close }
end
