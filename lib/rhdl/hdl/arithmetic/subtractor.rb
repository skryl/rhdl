# HDL Subtractor
# Subtractor using 2's complement

module RHDL
  module HDL
    class Subtractor < Component
      parameter :width, default: 8

      input :a, width: :width
      input :b, width: :width
      input :bin       # Borrow in
      output :diff, width: :width
      output :bout     # Borrow out
      output :overflow

      behavior do
        bits = port_width(:a)
        diff_result = local(:diff_result, a - b - bin, width: bits)
        diff <= diff_result

        # Borrow out: set when a < b + bin (unsigned comparison)
        # Note: parentheses required due to operator precedence (<= and < are same precedence)
        b_plus_bin = local(:b_plus_bin, b + bin, width: bits + 1)
        bout <= (a < b_plus_bin)

        # Overflow for signed arithmetic: when operand signs differ
        # and result sign differs from minuend sign
        a_sign = local(:a_sign, a[bits - 1], width: 1)
        b_sign = local(:b_sign, b[bits - 1], width: 1)
        diff_sign = local(:diff_sign, diff_result[bits - 1], width: 1)
        overflow <= (a_sign ^ b_sign) & (diff_sign ^ a_sign)
      end
    end
  end
end
