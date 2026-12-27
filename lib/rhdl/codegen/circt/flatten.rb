# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # Compatibility entry point for callers holding a Ruby node package.
      # The verified HW definitions own hierarchy and port ordering.
      module Flatten
        module_function

        def to_flat_module(nodes_or_package, top:, prefix: '')
          modules = nodes_or_package.is_a?(IR::Package) ? nodes_or_package.modules : Array(nodes_or_package)
          name = top.to_s
          unless modules.any? { |mod| mod.name.to_s == name }
            raise KeyError, "Top module '#{name}' not found in CIRCT package"
          end

          Design.from_mlir(MLIR.generate(modules), top: name).flat(prefix: prefix)
        end
      end
    end
  end
end
