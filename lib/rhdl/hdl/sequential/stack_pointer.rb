# HDL Stack Pointer
# Stack Pointer Register
# Synthesizable via Sequential DSL

require_relative '../../dsl/behavior'
require_relative '../../dsl/sequential'

module RHDL
  module HDL
    class StackPointer < SequentialComponent
      include RHDL::DSL::Behavior
      include RHDL::DSL::Sequential

      parameter :width, default: 8
      parameter :initial_rhdl, default: -> { (1 << @width) - 1 }

      input :clk
      input :rst, default: 0
      input :push, default: 0     # Decrement SP
      input :pop, default: 0      # Increment SP
      output :q, width: :width
      output :empty   # SP at its reset value
      output :full    # SP at 0 (full stack)

      # Sequential block for stack pointer
      # Push decrements, pop increments (6502-style stack)
      sequential clock: :clk, reset: :rst, reset_values: { q: :initial_rhdl } do
        # Priority: push > pop
        sp_dec = q - lit(1, width: q.width)
        sp_inc = q + lit(1, width: q.width)
        q <= mux(push, sp_dec, mux(pop, sp_inc, q))
      end

      # Combinational outputs for empty/full flags
      behavior do
        empty <= (q == lit(param(:initial_rhdl), width: q.width))
        full <= (q == lit(0, width: q.width))
      end
    end
  end
end
