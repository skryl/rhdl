# frozen_string_literal: true

require 'digest/sha2'
require 'open3'

module RHDL
  module Codegen
    module CIRCT
      # Every compilation is checked as one translation unit by the same CIRCT
      # release. The cache contains only successful content digests, never DSL
      # classes, mutable module graphs, failed checks or unbounded text.
      module Verifier
        RELEASE = 'firtool-1.143.0'
        LIMIT = 128
        FLAGS = %w[--mlir-disable-threading --emit-bytecode].freeze
        @verified = {}
        @checked = {}
        @lock = Mutex.new

        module_function

        def identity
          executable.last
        end

        def compatible_version?(output)
          output.match?(/CIRCT\s+#{Regexp.escape(RELEASE)}(?:-|\s|\z)/)
        end

        def require_tool!(tool)
          path, identity = executable(tool)
          @lock.synchronize { check_version!(path, identity) }
          path
        end

        def verify!(mlir)
          path, identity = executable
          key = [identity, FLAGS, Digest::SHA256.hexdigest(mlir)]
          @lock.synchronize do
            previous = @verified.delete(key)
            return @verified[key] = previous if previous

            check_version!(path, identity)
          end

          bytecode, error, status = Open3.capture3(path, *FLAGS, stdin_data: mlir, binmode: true)
          unless status.success? && bytecode.start_with?("ML\xefR".b)
            raise ArgumentError, "CIRCT verification failed (#{RELEASE})\n#{error}"
          end

          # Preserve SSA names and provenance in the key even where CIRCT can
          # discard them during serialization.
          fingerprint = Digest::SHA256.new.update(RELEASE).update(key.last).update(bytecode).hexdigest.freeze
          @lock.synchronize do
            @verified.shift if @verified.size >= LIMIT
            @verified[key] = fingerprint
          end
        end

        def executable(tool = 'circt-opt')
          dirs = tool.include?(File::SEPARATOR) ? [Dir.pwd] : ENV.fetch('PATH', '').split(File::PATH_SEPARATOR)
          dirs.each do |dir|
            path = File.expand_path(tool, dir)
            next unless File.file?(path) && File.executable?(path)

            stat = File.stat(path)
            return [path, [path, stat.dev, stat.ino, stat.size, stat.mtime, stat.ctime]]
          end
          raise RuntimeError, "#{tool} (CIRCT #{RELEASE}) is required for compilation. Install the pinned CIRCT tools and add bin to PATH."
        end

        def check_version!(path, identity)
          tool = File.basename(path)
          return if @checked[tool] == identity

          out, status = Open3.capture2e(path, '--version')
          version = out[/CIRCT\s+(\S+)/, 1]
          unless status.success? && compatible_version?(out)
            raise RuntimeError, "#{tool} requires CIRCT #{RELEASE}, found #{version || out.strip.inspect} at #{path}"
          end
          @checked[tool] = identity
        end
        private_class_method :executable, :check_version!
      end
    end
  end
end
