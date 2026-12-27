# HDL ALU
# Full ALU with multiple operations
# Op codes:
#   0000 = ADD
#   0001 = SUB
#   0010 = AND
#   0011 = OR
#   0100 = XOR
#   0101 = NOT A
#   0110 = SHL (shift left)
#   0111 = SHR (shift right logical)
#   1000 = SAR (shift right arithmetic)
#   1001 = ROL (rotate left)
#   1010 = ROR (rotate right)
#   1011 = MUL (low word of product)
#   1100 = DIV (quotient)
#   1101 = MOD (remainder)
#   1110 = INC (increment A)
#   1111 = DEC (decrement A)

require_relative '../../dsl/behavior'

module RHDL
  module HDL
    class ALU < Component
      include RHDL::DSL::Behavior

      # Operation constants
      OP_ADD = 0
      OP_SUB = 1
      OP_AND = 2
      OP_OR  = 3
      OP_XOR = 4
      OP_NOT = 5
      OP_SHL = 6
      OP_SHR = 7
      OP_SAR = 8
      OP_ROL = 9
      OP_ROR = 10
      OP_MUL = 11
      OP_DIV = 12
      OP_MOD = 13
      OP_INC = 14
      OP_DEC = 15

      parameter :width, default: 8

      input :a, width: :width
      input :b, width: :width
      input :op, width: 4
      input :cin, default: 0
      output :result, width: :width
      output :cout
      output :zero
      output :negative
      output :overflow

      behavior do
        select_case = lambda do |selector, selector_width, cases, default|
          cases.reverse.reduce(default) do |acc, (match_value, expr)|
            mux(selector == lit(match_value, width: selector_width), expr, acc)
          end
        end

        bits = a.width
        msb = bits - 1
        zero_word = lit(0, width: bits)
        one = lit(1, width: bits)

        add_full = a + b + cin
        add_result = add_full[msb..0]
        add_cout = add_full[bits]
        add_overflow = (a[msb] == b[msb]) & (add_result[msb] != a[msb])

        sub_result = (a - b - cin)[msb..0]
        sub_cout = a < (b + cin)
        sub_overflow = (a[msb] != b[msb]) & (sub_result[msb] != a[msb])

        and_result = a & b
        or_result = a | b
        xor_result = a ^ b
        not_result = ~a

        # Shifts and rotations use a count modulo the operand width.
        shift_amt = if bits == 1
                      zero_word
                    elsif (bits & msb).zero?
                      b[(msb.bit_length - 1)..0]
                    else
                      b % lit(bits, width: bits)
                    end
        reverse_amt = lit(bits, width: bits) - shift_amt
        shl_result = a << shift_amt
        shr_result = a >> shift_amt
        sar_result = a.shrs(shift_amt)
        rol_result = shl_result | (a >> reverse_amt)
        ror_result = shr_result | (a << reverse_amt)

        mul_full = a * b
        mul_result = mul_full[msb..0]
        mul_cout = mul_full[(2 * bits - 1)..bits] != zero_word
        div_cout = b == zero_word
        div_result = mux(div_cout, zero_word, a / b)
        mod_result = mux(div_cout, zero_word, a % b)

        inc_full = a + one
        inc_result = inc_full[msb..0]
        inc_cout = inc_full[bits]
        inc_overflow = a == lit((1 << msb) - 1, width: bits)
        dec_result = (a - one)[msb..0]
        dec_cout = a == zero_word
        dec_overflow = a == lit(1 << msb, width: bits)

        results = [
          [OP_ADD, add_result],
          [OP_SUB, sub_result],
          [OP_AND, and_result],
          [OP_OR, or_result],
          [OP_XOR, xor_result],
          [OP_NOT, not_result],
          [OP_SHL, shl_result],
          [OP_SHR, shr_result],
          [OP_SAR, sar_result],
          [OP_ROL, rol_result],
          [OP_ROR, ror_result],
          [OP_MUL, mul_result],
          [OP_DIV, div_result],
          [OP_MOD, mod_result],
          [OP_INC, inc_result],
          [OP_DEC, dec_result]
        ]
        selected_result = select_case.call(op, 4, results, add_result)
        result <= selected_result

        # Select cout based on opcode
        cout <= select_case.call(
          op,
          4,
          [
            [OP_ADD, add_cout],
            [OP_SUB, sub_cout],
            [OP_AND, lit(0, width: 1)],
            [OP_OR, lit(0, width: 1)],
            [OP_XOR, lit(0, width: 1)],
            [OP_NOT, lit(0, width: 1)],
            [OP_SHL, a[msb]],
            [OP_SHR, a[0]],
            [OP_SAR, a[0]],
            [OP_ROL, a[msb]],
            [OP_ROR, a[0]],
            [OP_MUL, mul_cout],
            [OP_DIV, div_cout],
            [OP_MOD, div_cout],
            [OP_INC, inc_cout],
            [OP_DEC, dec_cout]
          ],
          add_cout
        )

        # Select overflow based on opcode
        overflow <= select_case.call(
          op,
          4,
          [
            [OP_ADD, add_overflow],
            [OP_SUB, sub_overflow],
            [OP_AND, lit(0, width: 1)],
            [OP_OR, lit(0, width: 1)],
            [OP_XOR, lit(0, width: 1)],
            [OP_NOT, lit(0, width: 1)],
            [OP_SHL, lit(0, width: 1)],
            [OP_SHR, lit(0, width: 1)],
            [OP_SAR, lit(0, width: 1)],
            [OP_ROL, lit(0, width: 1)],
            [OP_ROR, lit(0, width: 1)],
            [OP_MUL, lit(0, width: 1)],
            [OP_DIV, lit(0, width: 1)],
            [OP_MOD, lit(0, width: 1)],
            [OP_INC, inc_overflow],
            [OP_DEC, dec_overflow]
          ],
          add_overflow
        )

        # Zero and negative flags depend on result
        zero <= mux(selected_result == zero_word, lit(1, width: 1), lit(0, width: 1))
        # Select the sign independently to avoid chained dynamic packed-array
        # selects that Icarus cannot elaborate in firtool's SystemVerilog.
        signs = results.map { |opcode, word| [opcode, word[msb]] }
        negative <= select_case.call(op, 4, signs, add_result[msb])
      end
    end
  end
end
