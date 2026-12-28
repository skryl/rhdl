# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Game Boy checkpoint pin layout' do
  let(:native) { RHDL::Sim::Native::IR }
  let(:design) do
    RHDL::Codegen::CIRCT::Design.from_mlir(<<~MLIR)
      hw.module @board(in %pin: i129, in %clk_sys: i1, in %speedup: i1,
                       out lcd_clkena: i1, out lcd_data_gb: i2) {
        %lcd = comb.extract %pin from 64 : (i129) -> i2
        hw.output %speedup, %lcd : i1, i2
      }
    MLIR
  end

  %i[interpreter compiler].each do |backend|
    it "round-trips a nonzero 129-bit pin and validates the entire image before mutating #{backend}" do
      skip "#{backend} unavailable" unless native.const_get("#{backend.to_s.upcase}_AVAILABLE")

      sim = native::Simulator.new(native.compiled_plan(design, backend: backend), backend: backend)
      pattern = (1 << 128) | (3 << 64) | 17
      sim.poke('pin', pattern)
      sim.evaluate
      bytes = sim.send(:runner_mem_read, 11, 0, 256 * 1024, 0).pack('C*')
      expect(bytes).not_to be_empty
      expect(bytes.getbyte(3)).to eq(2)

      sim.poke('pin', 5)
      # The first pin starts after the 20-byte header. Only bit zero
      # of its last byte belongs to the 129-bit value.
      [bytes.dup.tap { |b| b.setbyte(20 + 16, 3) },
       bytes.dup.tap { |b| b.setbyte(3, 1) }, bytes.chop].each do |invalid|
        expect(sim.send(:runner_mem, 0, 11, 0, invalid, 0)).to eq(0)
        expect(sim.peek('pin')).to eq(5)
      end
      expect(sim.send(:runner_mem, 0, 11, 0, bytes, 0)).to eq(bytes.bytesize)
      expect(sim.peek('pin')).to eq(pattern)
      sim.evaluate
      expect(sim.peek('lcd_data_gb')).to eq(3)
    ensure
      sim&.close
    end
  end
end
