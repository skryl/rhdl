# frozen_string_literal: true

module RHDL
  module Synth
    # Synthesis binary operation
    class BinaryOp < Expr
      attr_reader :op, :left, :right

      def initialize(op, left, right, width)
        @op = op
        @left = left
        @right = right
        super(width)
      end

      def to_ir(cache = nil)
        memoize_ir(cache) do
          ir_op = @op == :le ? :<= : @op
          RHDL::Codegen::CIRCT::IR::BinaryOp.from_dsl(
            op: ir_op,
            left: @left.to_ir(cache),
            right: @right.to_ir(cache),
            width: @width
          )
        end
      end
    end
  end
end
