# frozen_string_literal: true

module RHDL
  module Examples
    # Runner APIs accept a file name, a binary string or an array of bytes.
    module RunnerInput
      def self.bytes(source)
        return source unless source.is_a?(String)
        return source if source.include?("\0") || !File.exist?(source)

        File.binread(source)
      end
    end
  end
end
