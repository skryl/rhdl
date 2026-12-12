# frozen_string_literal: true

require 'spec_helper'

RSpec.describe RHDL::Examples::AO486::Unit::SourceFileDriver::ExpressionSignatures do
  let(:ir) { RHDL::Codegen::CIRCT::IR }
  let(:input) { ir::Signal.new(name: 'a', width: 4) }
  let(:limit) { ir::Literal.new(value: 7, width: 4) }

  def binary(op, left, right)
    ir::BinaryOp.new(op: op, left: left, right: right, width: 1)
  end

  { :<= => :<, :>= => :> }.each do |inclusive, strict|
    it "matches #{inclusive} only when the strict comparison and equality use the same operands" do
      expected = subject.expr_signature(binary(inclusive, input, limit))
      comparison = binary(strict, input, limit)
      equality = binary(:==, input, limit)
      different = binary(:==, input, ir::Literal.new(value: 8, width: 4))

      expect(subject.expr_signature(binary(:|, comparison, equality))).to eq(expected)
      expect(subject.expr_signature(comparison)).not_to eq(expected)
      expect(subject.expr_signature(binary(:|, comparison, different))).not_to eq(expected)
      expect(subject.expr_signature(binary(inclusive, limit, input))).not_to eq(expected)
    end
  end
end
