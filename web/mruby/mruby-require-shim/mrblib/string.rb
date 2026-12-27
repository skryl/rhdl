# frozen_string_literal: true

# The embedded mruby has no Regexp. Match RHDL::Support::Inflections
# when deriving a child instance's Verilog module name.
class String
  unless method_defined?(:underscore)
    def underscore
      letters = gsub('::', '/').tr('-', '_').chars
      name = +''
      letters.each_with_index do |char, i|
        if i > 0 && char.between?('A', 'Z')
          prev = letters[i - 1]
          word = prev.between?('a', 'z') || prev.between?('0', '9')
          acronym = prev.between?('A', 'Z') && letters[i + 1].to_s.between?('a', 'z')
          name << '_' if word || acronym
        end
        name << char
      end
      name.downcase
    end
  end
end
