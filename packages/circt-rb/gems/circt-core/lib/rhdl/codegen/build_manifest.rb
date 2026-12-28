# frozen_string_literal: true

require 'digest/sha2'
require 'fileutils'
require 'json'
require 'open3'
require_relative 'atomic_file'

module RHDL
  module Codegen
    # Board adapters can produce several files that must agree (for example
    # a shared library and the Arcilator layout that describes its state).
    # Publish a receipt for the complete set only after a successful build.
    module BuildManifest
      # Only self-contained generated inputs may use a stable logical name
      # across temporary workspaces. Keep paths for sources with includes.
      def self.build(inputs:, outputs:, options:, tools: [], input_names: {}, path: "#{outputs.fetch(0)}.build.json")
        FileUtils.mkdir_p(File.dirname(path))
        File.open("#{path}.lock", 'a') do |lock|
          lock.flock(File::LOCK_EX)
          sources = [__FILE__, *inputs].uniq
          before = digests(sources, input_names)
          identity = {
            schema: 1, platform: RUBY_PLATFORM, inputs: before, options: options,
            tools: tools.uniq.to_h { |tool| [tool, version(tool)] }
          }
          if File.file?(path) && outputs.all? { |file| File.file?(file) && !File.symlink?(file) }
            expected = JSON.generate(identity.merge(outputs: digests(outputs)))
            return false if File.binread(path) == expected.b
          end

          # A failed build can leave partial files, even when the old inputs
          # are restored later. Invalidate the old receipt before invoking it.
          File.unlink(path) if File.exist?(path)
          yield
          raise "Build inputs changed while producing #{path}" unless before == digests(sources, input_names)

          outputs.each do |file|
            raise "Missing or invalid build output #{file}" unless File.file?(file) && !File.symlink?(file)
          end
          receipt = JSON.generate(identity.merge(outputs: digests(outputs)))
          AtomicFile.write(path) { |file| file.write(receipt) }
          true
        end
      end

      def self.digests(paths, names = {})
        paths.map { |file| [names.fetch(file, file), Digest::SHA256.file(file).hexdigest] }
      end

      def self.version(tool)
        version, status = Open3.capture2e(tool, '--version')
        status.success? ? version.strip : nil
      rescue Errno::ENOENT
        # Some boards choose among optional host compilers at build time.
        nil
      end

      private_class_method :digests, :version
    end
  end
end
