# HDL Increment/Decrement Unit
# Increment or decrement by 1

module RHDL
  module HDL
    class IncDec < Component
      parameter :width, default: 8

      input :a, width: :width
      input :inc    # 1 = increment, 0 = decrement
      output :result, width: :width
      output :cout  # Carry/borrow

      behavior do
        bits = port_width(:a)
        # Compute both increment and decrement results
        inc_result = local(:inc_result, a + lit(1, width: bits), width: bits)
        dec_result = local(:dec_result, a - lit(1, width: bits), width: bits)

        # Select result based on inc flag
        # mux(cond, when_true, when_false): when inc=1, use inc_result; when inc=0, use dec_result
        result <= mux(inc, inc_result, dec_result)

        # Carry/borrow detection
        # Overflow on increment when all input bits are set
        # Underflow on decrement when the input is zero
        inc_cout = local(:inc_cout, a == lit((1 << bits) - 1, width: bits), width: 1)
        dec_cout = local(:dec_cout, a == lit(0, width: bits), width: 1)
        cout <= mux(inc, inc_cout, dec_cout)
      end
    end
  end
end
