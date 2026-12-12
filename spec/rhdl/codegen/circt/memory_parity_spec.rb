# frozen_string_literal: true

require 'spec_helper'
require_relative '../../../support/synth_memory'

RSpec.describe 'CIRCT memory parity', timeout: 90 do
  %i[interpreter jit compiler].each do |backend|
    %i[to_circt_runtime_json to_mlir_hierarchy].each do |format|
      it "indexes initialized ROM words by ascending address on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::SynthRom
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        values = 4.times.map do |address|
          sim.poke('addr', address)
          sim.evaluate
          sim.peek('q')
        end
        expect(values).to eq([1, 2, 0xfe, 4])
      ensure
        sim&.close
      end

      it "samples updated data at a derived memory clock edge on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::DerivedMemory
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        sim.poke('we', 1)
        sim.poke('d', 0x42)
        sim.poke('clk', 0)
        sim.evaluate
        sim.poke('clk', 1)
        sim.tick
        expect(sim.peek('q')).to eq(0x42)
        sim.poke('clk', 0)
        sim.poke('d', 0x77)
        sim.evaluate
        sim.poke('clk', 1)
        sim.tick
        expect(sim.peek('q')).to eq(0x42)
      ensure
        sim&.close
      end

      it "samples both ports once per edge on #{backend} from #{format}" do
        design = RHDL::SpecFixtures::SynthMemory
        sim = RHDL::Sim::Native::IR::Simulator.new(design.public_send(format), backend: backend)
        step = lambda do |clock|
          sim.poke('clk', clock)
          clock.zero? ? sim.evaluate : sim.tick
          [sim.peek('q'), sim.peek('sample')]
        end
        sim.poke('we', 1)
        sim.poke('d', 0xa5)
        sim.poke('addr', 2)
        expect(step.call(0)).to eq([0, 0])
        expect(step.call(1)).to eq([0xa5, 0])
        sim.poke('d', 0x42)
        expect(step.call(1)).to eq([0xa5, 0])
        step.call(0)
        expect(step.call(1)).to eq([0x42, 0xa5])
        sim.poke('we', 0)
        step.call(0)
        expect(step.call(1)).to eq([0x42, 0x42])
        sim.poke('addr', 1)
        expect(step.call(0)).to eq([0, 0x42])
      ensure
        sim&.close
      end
    end
  end
end
