# frozen_string_literal: true

require_relative '../../../../lib/rhdl'

module RHDL
  module Examples
    module GameBoy
      # Digital model of the reference DAC. The release counter reloads
      # at 100 and moves the signed level one unit on the zero count.
      class AudioDac < RHDL::HDL::SequentialComponent
        include RHDL::DSL::Sequential

        input :clk
        input :ce
        input :reset
        input :active
        input :remove_pops
        input :sample, width: 4
        output :level, width: 9
        wire :decay, width: 7

        sequential clock: :clk, reset: :reset, reset_values: { decay: 0, level: 0 } do
          expire = decay == lit(0, width: 7)
          decrement = decay - lit(1, width: 7)
          decay <= mux(ce, mux(active | expire, lit(100, width: 7), decrement), decay)
          inverted = cat(sample ^ lit(7, width: 4), lit(0, width: 5))
          linear = cat(lit(0, width: 1), sample, lit(0, width: 4))
          value = mux(remove_pops, linear, inverted)
          toward_zero = mux(level[8], level + lit(1, width: 9), level - lit(1, width: 9))
          released = mux(expire & (level != lit(0, width: 9)), toward_zero, level)
          level <= mux(ce, mux(active, value, released), level)
        end
      end
    end
  end
end
