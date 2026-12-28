# frozen_string_literal: true

require 'digest/sha2'
require 'open3'

module RHDL
  module Codegen
    module CIRCT
      class InvalidModule < ArgumentError; end

      # Retain bounded, immutable verification results. The executable identity
      # is checked even on a cache hit and failed compilations are never cached.
      module Verifier
        RELEASE = 'firtool-1.143.0'
        Verified = Struct.new(:fingerprint, :bytecode)
        LIMIT = 128
        MAX_BYTES = 16 * 1024 * 1024
        @bytes = 0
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
          compile(mlir).fingerprint
        end

        def compile(mlir)
          path, identity = executable
          key = [identity, FLAGS, Digest::SHA256.hexdigest(mlir)]
          @lock.synchronize do
            previous = @verified.delete(key)
            return @verified[key] = previous if previous

            check_version!(path, identity)
          end

          bytecode, error, status = Open3.capture3(path, *FLAGS, stdin_data: mlir, binmode: true)
          unless status.success? && bytecode.start_with?("ML\xefR".b)
            raise InvalidModule, "CIRCT verification failed (#{RELEASE})\n#{error}"
          end

          # Preserve SSA names and provenance in the key even where CIRCT can
          # discard them during serialization.
          fingerprint = Digest::SHA256.new.update(RELEASE).update(key.last).update(bytecode).hexdigest.freeze
          bytecode = mlir.b if mlir.b.start_with?("ML\xefR".b)
          unit = Verified.new(fingerprint, bytecode.freeze).freeze
          return unit if bytecode.bytesize > MAX_BYTES

          @lock.synchronize do
            return @verified[key] if @verified.key?(key)

            while @verified.size >= LIMIT || @bytes + bytecode.bytesize > MAX_BYTES
              @bytes -= @verified.shift.last.bytecode.bytesize
            end
            @bytes += bytecode.bytesize
            @verified[key] = unit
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
