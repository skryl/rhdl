# frozen_string_literal: true

module RHDL
  module DSL
    # Signed CIRCT operations use fixed-width two's complement operands.
    # Their results are bit vectors just like the ordinary DSL operators.
    module Signed
      PREDICATES = { slt: :<, sle: :<=, sgt: :>, sge: :>= }.freeze
      METHODS = { shrs: :'>>>', divs: :divs, mods: :mods, slt: :slt, sle: :sle, sgt: :sgt, sge: :sge }.freeze
      OPS = METHODS.values.freeze

      METHODS.each do |name, op|
        define_method(name) do |other|
          signed_binary(op, other, PREDICATES.key?(op) ? 1 : width)
        end
      end

      def self.evaluate(op, left, right, bits)
        modulus = 1 << bits
        sign = modulus >> 1
        lhs = ((left + sign) % modulus) - sign
        rhs = right % modulus
        return lhs >> [rhs, bits].min if op == :'>>>'

        rhs -= modulus if rhs >= sign
        predicate = PREDICATES[op]
        return lhs.public_send(predicate, rhs) ? 1 : 0 if predicate
        return nil if rhs.zero?

        # Ruby's integer division rounds down. CIRCT truncates toward zero.
        quotient = (lhs.abs / rhs.abs) * (lhs.negative? == rhs.negative? ? 1 : -1)
        op == :divs ? quotient : lhs - quotient * rhs
      end
    end
  end
end
