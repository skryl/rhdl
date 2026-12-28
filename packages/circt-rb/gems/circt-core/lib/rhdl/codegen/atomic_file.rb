# frozen_string_literal: true

require 'tempfile'

module RHDL
  module Codegen
    # Keep the last complete artifact visible until the new one is closed.
    module AtomicFile
      def self.write(path)
        Tempfile.create([".#{File.basename(path)}-", '.tmp'], File.dirname(path)) do |file|
          yield file
          file.chmod(File.exist?(path) ? File.stat(path).mode & 0o777 : 0o666 & ~File.umask)
          file.close
          File.rename(file.path, path)
        end
      end
    end
  end
end
