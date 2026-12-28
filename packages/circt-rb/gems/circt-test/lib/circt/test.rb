# frozen_string_literal: true

require 'circt/sim'

module CIRCT
  module Test
    # Run identical pin transitions against a Ruby component or a model
    # session. A commit samples pending edges. Other vectors only settle.
    def self.check(dut, vectors)
      reference = dut.respond_to?(:set_input) && dut.respond_to?(:get_output)
      vectors.each_with_index.map do |vector, index|
        inputs = vector.fetch(:inputs)
        if reference
          inputs.each { |pin, value| dut.set_input(pin, value) }
          dut.propagate
        else
          inputs.each { |pin, value| dut.poke(pin, value) }
          vector[:commit] ? dut.commit : dut.evaluate
        end

        vector.fetch(:outputs).to_h do |pin, expected|
          actual = reference ? dut.get_output(pin) : dut.peek(pin)
          if actual != expected
            name = reference ? :ruby : dut.backend
            raise "#{name} vector #{index} #{inputs.inspect} #{pin} expected=#{expected} actual=#{actual}"
          end
          [pin, actual]
        end
      end
    end
  end
end
