# frozen_string_literal: true

require 'spec_helper'

module RHDL
  module SpecFixtures
    # Each bus passes its peer's high bits back through its own low bits.
    # The word-level dependency graph cycles, but no bit feeds itself.
    class PackedWiring < RHDL::Sim::Component
      input :a, width: 3
      input :b, width: 3
      output :left, width: 6
      output :right, width: 6
      output :combined, width: 6
      wire :copy, width: 6
      include RHDL::DSL::Behavior

      behavior do
        combined <= cat(left[2..0], right[2..0])
        left <= cat(a[2], a[1..0], right[5..3])
        right <= cat(b[2], b[1..0], copy[5..3])
        copy <= left
      end
    end
  end
end

RSpec.describe 'CIRCT packed bus dependencies' do
  %i[interpreter jit compiler].each do |backend|
    %i[plan json].each do |input|
      it "propagates independent slices in one #{backend} evaluation from #{input}" do
        design = RHDL::SpecFixtures::PackedWiring.to_circt_design
        payload = input == :plan ? design : design.runtime_json
        sim = RHDL::Sim::Native::IR::Simulator.new(payload, backend: backend)
        [[3, 5], [7, 0], [2, 6]].each do |a, b|
          sim.poke('a', a)
          sim.poke('b', b)
          sim.evaluate
          expect(sim.peek('combined')).to eq((b << 3) | a)
          expect(sim.peek('left')).to eq((a << 3) | b)
          expect(sim.peek('right')).to eq((b << 3) | a)
        end
      ensure
        sim&.close if sim.respond_to?(:close)
      end
    end
  end
end
