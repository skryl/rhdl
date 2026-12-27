# HDL Add-Subtract Unit
# Combined adder/subtractor

module RHDL
  module HDL
    class AddSub < Component
      parameter :width, default: 8

      input :a, width: :width
      input :b, width: :width
      input :sub      # 0 = add, 1 = subtract
      output :result, width: :width
      output :cout
      output :overflow
      output :zero
      output :negative

      behavior do
        bits = port_width(:a)
        # Compute sum and difference
        sum_result = local(:sum_result, a + b, width: bits)
        diff_result = local(:diff_result, a - b, width: bits)

        # Select result based on sub flag (mux returns when_true if condition != 0)
        # When sub=1: diff_result; when sub=0: sum_result
        result <= mux(sub, diff_result, sum_result)

        # Carry/borrow out
        # The carry is the bit above the sum.
        # For subtraction: borrow is 1 when a < b
        add_carry = local(:add_carry, (a + b)[bits], width: 1)
        sub_borrow = local(:sub_borrow, a < b, width: 1)
        cout <= mux(sub, sub_borrow, add_carry)

        # Sign bits for overflow detection
        a_sign = local(:a_sign, a[bits - 1], width: 1)
        b_sign = local(:b_sign, b[bits - 1], width: 1)
        result_val = local(:result_val, mux(sub, diff_result, sum_result), width: bits)
        r_sign = local(:r_sign, result_val[bits - 1], width: 1)

        # Overflow detection:
        # Addition: overflow when operand signs are same but result sign differs
        # Subtraction: overflow when operand signs differ and result sign differs from a
        add_overflow = local(:add_overflow, (a_sign == b_sign) & (r_sign ^ a_sign), width: 1)
        sub_overflow = local(:sub_overflow, (a_sign ^ b_sign) & (r_sign ^ a_sign), width: 1)
        overflow <= mux(sub, sub_overflow, add_overflow)

        # Zero and negative flags
        zero <= (result_val == lit(0, width: bits))
        negative <= r_sign
      end
    end
  end
end
