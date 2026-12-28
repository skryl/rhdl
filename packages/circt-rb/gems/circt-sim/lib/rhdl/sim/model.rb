# frozen_string_literal: true

require 'digest/sha2'
require 'fileutils'
require 'json'
require 'tmpdir'

module RHDL
  module Sim
    # A manifest addresses one immutable model. Validate all input identities
    # before reuse and the actual file bytes on every open. A bad hit is an
    # error, never an invitation to run a different build.
    class Model
      ABI = 1
      SOURCE_FILE = 'sources.json'
      attr_reader :path, :manifest

      def self.build(design, backend:, file:, tools:, target: RUBY_PLATFORM, cache: nil,
                     capabilities: [:signals], debug: false, **options)
        design.executable!
        features = capabilities.map(&:to_s).uniq.sort
        sources = debug && JSON.generate(design.debug_map.to_h)
        source_digest = sources && Digest::SHA256.hexdigest(sources)
        identity = { backend: backend.to_s, abi: ABI, target: target, tools: tools, options: options,
                     circt: Codegen::CIRCT::Verifier::RELEASE, capabilities: features }
        key = design.model_key(backend, target: target, abi: ABI, tools: tools, options: options,
                              capabilities: features, source_files: source_digest)
        root = File.expand_path(cache || File.join(ENV.fetch('XDG_CACHE_HOME') { '~/.cache' }, 'rhdl', 'models'))
        dir = File.join(root, key)
        FileUtils.mkdir_p(root, mode: 0o700)
        File.open("#{dir}.lock", 'w', 0o600) do |lock|
          lock.flock(File::LOCK_EX)
          unless File.directory?(dir)
            temp = Dir.mktmpdir('build-', root)
            begin
              output = File.join(temp, file)
              Dir.mktmpdir('work-', root) { |work| yield output, work, key }
              info = identity.merge(
                model_id: key, profile: design.class::PROFILE, top: design.top_name,
                fingerprint: design.fingerprint, mlir_sha256: Digest::SHA256.hexdigest(design.mlir),
                ports: design.interface.map(&:to_h), file: file, sha256: Digest::SHA256.file(output).hexdigest
              )
              if sources
                map = File.join(temp, SOURCE_FILE)
                File.binwrite(map, sources)
                info[:source_sha256] = source_digest
              end
              info[:manifest_sha256] = Digest::SHA256.hexdigest(JSON.generate(info))
              File.write(File.join(temp, 'manifest.json'), JSON.pretty_generate(info) + "\n")
              File.rename(temp, dir)
            ensure
              FileUtils.remove_entry(temp) if File.exist?(temp)
            end
          end
        end
        load(dir, model_id: key, backend: backend, target: target)
      end

      def self.load(dir, model_id: nil, backend: nil, target: RUBY_PLATFORM)
        info = JSON.parse(File.read(File.join(dir, 'manifest.json')))
        # Guard against accidental metadata edits before interpreting port
        # widths or dispatching a runtime. Artifacts still require a trusted source.
        digest = info.delete('manifest_sha256')
        raise ArgumentError, 'Manifest digest mismatch' unless digest == Digest::SHA256.hexdigest(JSON.generate(info))
        info['manifest_sha256'] = digest
        raise ArgumentError, 'Incompatible model ABI' unless info.fetch('abi') == ABI
        raise ArgumentError, 'Incompatible model target' unless info.fetch('target') == target
        raise ArgumentError, 'Wrong model backend' if backend && info.fetch('backend') != backend.to_s
        raise ArgumentError, 'Stale model identity' if model_id && info.fetch('model_id') != model_id

        file = info.fetch('file')
        raise ArgumentError, 'Invalid model file' unless file.match?(/\A[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\z/)
        path = File.expand_path(file, dir)
        raise ArgumentError, 'Model must be a regular file' unless File.file?(path) && !File.symlink?(path)

        new(path, info).verify!
      end

      def initialize(path, manifest)
        @path = path.freeze
        @manifest = immutable(manifest)
        freeze
      end
      private_class_method :new

      def backend
        manifest.fetch('backend').to_sym
      end

      def model_id
        manifest.fetch('model_id')
      end

      def verify!
        raise ArgumentError, 'Model digest mismatch' unless Digest::SHA256.file(path).hexdigest == manifest.fetch('sha256')

        verify_sources! if manifest.key?('source_sha256')
        self
      end

      # Detailed mappings are optional so a saved model can run with only
      # the signal directory when source-level diagnostics are unnecessary.
      def origins(signal)
        return [] unless manifest.key?('source_sha256')

        map = JSON.parse(File.read(verify_sources!))
        map.fetch('signals').fetch(signal.to_s, []).flat_map do |id|
          map.fetch('operations').fetch(id).fetch('origins')
        end.uniq
      end

      private

      def verify_sources!
        file = File.join(File.dirname(path), SOURCE_FILE)
        unless File.file?(file) && !File.symlink?(file) &&
               Digest::SHA256.file(file).hexdigest == manifest.fetch('source_sha256')
          raise ArgumentError, 'Source map digest mismatch'
        end

        file
      end

      def immutable(value)
        case value
        when Hash then value.each_value { |v| immutable(v) }
        when Array then value.each { |v| immutable(v) }
        end
        value.freeze
      end
    end
  end
end
