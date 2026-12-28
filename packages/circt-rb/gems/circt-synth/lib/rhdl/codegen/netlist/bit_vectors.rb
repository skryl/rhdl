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
      end
    end
  end
end
