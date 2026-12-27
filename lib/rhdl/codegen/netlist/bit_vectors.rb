# frozen_string_literal: true

module RHDL
  module Codegen
    module Netlist
      # Little-endian vectors of primitive nets for fixed-width CIRCT ops.
      module BitVectors
        private

        def gate(type, *inputs, output: nil, value: nil)
          key = [type, inputs, value]
          existing = @primitives[key]
          return existing if existing

          output ||= @ir.new_net
          @ir.add_gate(type: type, inputs: inputs, output: output, value: value)
          @primitives[key] = output
        end

        def zero
          @zero ||= gate(:const, value: 0)
        end

        def one
          @one ||= gate(:const, value: 1)
        end

        def literal(value, width)
          Array.new(width) { |i| value.to_i[i].zero? ? zero : one }
        end

        def resize(bits, width)
          return bits if bits.size == width
          return bits.first(width) if bits.size > width

          bits + Array.new(width - bits.size, zero)
        end

        def reduce(type, bits)
          bits.reduce { |a, b| gate(type, a, b) }
        end

        def select_bits(select, yes, no, outputs = nil)
          yes.each_index.map do |i|
            yes[i] == no[i] ? yes[i] : gate(:mux, no[i], yes[i], select, output: outputs&.[](i))
          end
        end

        def match_integer(bits, value)
          return zero if value >= (1 << bits.length)

          reduce(:and, bits.each_index.map { |i| value[i].zero? ? gate(:not, bits[i]) : bits[i] })
        end

        def compare(op, a, b)
          case op
          when :==, :!=
            different = reduce(:or, a.each_index.map { |i| gate(:xor, a[i], b[i]) })
            op == :== ? gate(:not, different) : different
          when :< then subtract(a, b).last
          when :> then subtract(b, a).last
          when :<= then gate(:not, subtract(b, a).last)
          when :>= then gate(:not, subtract(a, b).last)
          end
        end

        def add(a, b)
          carry = zero
          a.each_index.map do |i|
            pair = gate(:xor, a[i], b[i])
            sum = gate(:xor, pair, carry)
            carry = gate(:or, gate(:and, a[i], b[i]), gate(:and, pair, carry)) if i < a.size - 1
            sum
          end
        end

        def subtract(a, b)
          borrow = zero
          result = a.each_index.map do |i|
            pair = gate(:xor, a[i], b[i])
            diff = gate(:xor, pair, borrow)
            borrow = gate(:or, gate(:and, gate(:not, a[i]), b[i]), gate(:and, gate(:not, pair), borrow))
            diff
          end
          [result, borrow]
        end

        def multiply(a, b)
          sum = Array.new(a.size, zero)
          b.each_with_index do |bit, shift|
            next if bit == zero

            partial = a.first(a.size - shift).map { |other| gate(:and, other, bit) }
            sum = add(sum, Array.new(shift, zero) + partial)
          end
          sum
        end

        # Restoring division shares one quotient/remainder network. Like the
        # native two-state engines, return zero for both on division by zero.
        def divide(a, b)
          width = a.size
          dividend = Array.new(width, zero)
          divisor = b + [zero]
          quotient = Array.new(width)
          (width - 1).downto(0) do |i|
            trial = [a[i]] + dividend
            difference, borrow = subtract(trial, divisor)
            quotient[i] = gate(:not, borrow)
            dividend = select_bits(borrow, trial.first(width), difference.first(width))
          end
          valid = reduce(:or, b)
          [quotient, dividend].map { |bits| bits.map { |bit| gate(:and, valid, bit) } }
        end

        def shift(bits, amount, op)
          amount.each_with_index do |bit, i|
            distance = 1 << i
            if distance >= bits.size
              return select_bits(reduce(:or, amount.drop(i)), Array.new(bits.size, zero), bits)
            end

            padding = Array.new(distance, zero)
            shifted = op == :<< ? padding + bits.first(bits.size - distance) : bits.drop(distance) + padding
            bits = select_bits(bit, shifted, bits)
          end
          bits
        end
      end
    end
  end
end
