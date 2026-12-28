# frozen_string_literal: true

module RHDL
  # Installed gems use the caller's directory for project inputs and outputs.
  # A development checkout also supports invocations outside the repository.
  module Workspace
    def self.root
      File.expand_path(ENV.fetch('CIRCT_WORKSPACE_ROOT') { checkout || Dir.pwd })
    end

    def self.checkout
      dir = __dir__
      until File.dirname(dir) == dir
        return dir if File.file?(File.join(dir, 'lib/rhdl.rb')) &&
                      File.directory?(File.join(dir, 'packages/circt-rb')) &&
                      File.directory?(File.join(dir, 'examples'))

        dir = File.dirname(dir)
      end
    end
  end
end
