# frozen_string_literal: true

require 'circt/core'
require 'rhdl/codegen/circt/mixed_sources'

module RHDL
  module Codegen
    module CIRCT
      # Only partial and historical assembly needs the compatibility reader.
      autoload :Import, 'rhdl/codegen/circt/import'
    end
  end
end

module CIRCT
  module Import
    # Return the typed report for a verified translation unit. Executable
    # designs enter through CIRCT.compile, including mixed-source inputs.
    def self.from_mlir(text, **options)
      RHDL::Codegen.import_circt_mlir(text, **options)
    end
  end
end
