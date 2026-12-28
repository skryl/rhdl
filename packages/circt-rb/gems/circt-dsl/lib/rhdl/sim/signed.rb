# frozen_string_literal: true

require 'rhdl/dsl/signed'

module RHDL
  module Sim
    module Signed
      include RHDL::DSL::Signed

      private

      def signed_binary(op, other, result_bits)
        result = RHDL::DSL::Signed.evaluate(op, to_i, other.to_i, width) || 0
        ValueProxy.create(result & MaskCache.mask(result_bits), result_bits, @context)
      end
    end
  end
end
