# frozen_string_literal: true

require 'open3'
require_relative 'native/ir/simulator'

module RHDL
  module Sim
    class Backends
      class Rust
        CAPABILITIES = %i[signals trace internal_probes].freeze

        def initialize(backend)
          @backend = backend
          @digest_lock = Mutex.new
        end

        # A large raised design can contain repeated decode expressions.
        # Preserve the source in the manifest and optimize a private copy.
        COMPACT = %w[--canonicalize --cse --canonicalize --cse].freeze

        def self.optimize(mlir)
          tool = RHDL::Codegen::CIRCT::Verifier.require_tool!('circt-opt')
          text, err, status = Open3.capture3(tool, '--mlir-disable-threading', '--mlir-print-debuginfo',
                                              *COMPACT, stdin_data: mlir)
          raise ArgumentError, "Rust lowering circt-opt failed\n#{err}" unless status.success? && !text.empty?

          text
        end

        def build(design, target:, cache: nil, optimize: false, debug: false)
          tools = { plan: Native::IR::Plan::VERSION, lowering: lowering_digest }
          options = optimize ? { optimize: true, passes: COMPACT } : {}
          Model.build(design, backend: @backend, file: 'model.rhdp', target: target, tools: tools, cache: cache,
                      capabilities: CAPABILITIES, debug: debug, **options) do |path, _, id|
            input = if optimize
                      text = self.class.optimize(design.runtime_mlir)
                      RHDL::Codegen::CIRCT::Design.from_mlir(text, top: design.top_name)
                    else
                      design
                    end
            plan = Native::IR::Plan.compile(input, backend: @backend, target: target, model_id: id)
            File.binwrite(path, plan.bytes)
          end
        end

        def lowering_digest
          core = Codegen::CIRCT::Host::RUBY_DIR
          sources = %w[plan_encoder.rb plan.rb].map { |file| File.join(__dir__, 'native/ir', file) }
          sources.concat(%w[typed_view.rb typed_memory.rb flat_names.rb ir.rb host.rb].map { |f| File.join(core, f) })
          sources.concat(Codegen::CIRCT::Host::SOURCES)
          # Reuse only the previous digest in this process. Recheck identity
          # on every build, including edits and atomic file replacement.
          @digest_lock.synchronize do
            identity = sources.map do |file|
              stat = File.stat(file)
              [file, stat.dev, stat.ino, stat.size, stat.mtime, stat.ctime]
            end
            return @digest if identity == @digest_sources

            digest = Digest::SHA256.hexdigest(sources.map { |file| Digest::SHA256.file(file).digest }.join)
            @digest_sources = identity
            @digest = digest.freeze
          end
        end

        def open(model)
          raise Unsupported, 'A WebAssembly model needs a WASM runtime' unless model.manifest['target'] == RUBY_PLATFORM

          require 'rhdl/sim/native/ir/simulator'
          plan = Native::IR::Plan.load(File.binread(model.path), model_id: model.model_id)
          Native::IR::Simulator.new(plan, backend: @backend)
        end
      end
    end
  end
end
