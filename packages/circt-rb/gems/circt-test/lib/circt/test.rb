# frozen_string_literal: true

require 'circt/sim'

module CIRCT
  module Test
    # Reuse an array of input/output maps across backend implementations.
    # Each vector describes one evaluation, including explicit clock edges.
    def self.check(session, vectors)
      vectors.each_with_index.map do |vector, index|
        vector.fetch(:inputs).each { |pin, value| session.poke(pin, value) }
        session.evaluate
        vector.fetch(:outputs).to_h do |pin, expected|
          actual = session.peek(pin)
          unless actual == expected
            raise "#{session.backend} vector #{index} #{pin} expected=#{expected} actual=#{actual}"
          end
          [pin, actual]
        end
      end
    end
  end
end
