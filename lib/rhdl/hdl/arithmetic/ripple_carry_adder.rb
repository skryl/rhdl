# HDL Ripple Carry Adder
# Multi-bit adder (synthesizable)

module RHDL
  module HDL
    class RippleCarryAdder < Component
      parameter :width, default: 8

      input :a, width: :width
      input :b, width: :width
      input :cin
      output :sum, width: :width
      output :cout
      output :overflow

      behavior do
        bits = port_width(:a)
        result = local(:result, a + b + cin, width: bits + 1)
        sum <= result[(bits - 1)..0]
        cout <= result[bits]

        # Overflow for signed arithmetic: when signs of operands match
        # but sign of result differs
        a_sign = local(:a_sign, a[bits - 1], width: 1)
        b_sign = local(:b_sign, b[bits - 1], width: 1)
        sum_sign = local(:sum_sign, result[bits - 1], width: 1)
        overflow <= (a_sign ^ sum_sign) & ~(a_sign ^ b_sign)
      end
    end
  end
end
