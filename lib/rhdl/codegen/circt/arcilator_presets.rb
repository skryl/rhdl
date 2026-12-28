# frozen_string_literal: true

require_relative 'host'

module RHDL
  module Codegen
    module CIRCT
      module ArcilatorPresets
        module_function

        # The host packs array registers with initial values on a private
        # copy. Keep the original file when no register needs conversion.
        def prepare(input_path, output_path)
          packed = Host.run('arc-presets', File.binread(input_path))
          return input_path if packed.empty?

          File.binwrite(output_path, packed)
          output_path
        end

        # The optional initializer is part of the state layout. It must run
        # once per fresh state, before driving inputs or evaluating an edge.
        def initializer(symbol)
          if symbol.nil? || symbol == ''
            return 'static inline void rhdl_arc_initialize(void *state) { (void)state; }'
          end
          unless symbol.is_a?(String) && symbol.match?(/\A[a-zA-Z_][a-zA-Z0-9_]*\z/)
            raise ArgumentError, "Invalid Arcilator initializer #{symbol.inspect}"
          end

          <<~C
            #ifdef __cplusplus
            extern "C"
            #endif
            void #{symbol}(void *);
            static inline void rhdl_arc_initialize(void *state) { #{symbol}(state); }
          C
        end
      end
    end
  end
end
