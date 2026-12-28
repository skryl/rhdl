# frozen_string_literal: true

# The DSL uses Ruby's signed bit length when inferring literal widths.
class Integer
  unless method_defined?(:bit_length)
    def bit_length
      magnitude = self < 0 ? ~self : self
      magnitude == 0 ? 0 : magnitude.to_s(2).length
    end
  end
end
