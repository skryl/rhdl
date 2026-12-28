# frozen_string_literal: true

require 'rhdl/workspace'

module RHDL
  module Examples
    def self.root
      File.expand_path(ENV.fetch('CIRCT_EXAMPLES_ROOT', File.join(Workspace.root, 'examples')))
    end
  end
end

module CIRCT
  Examples = RHDL::Examples
end
