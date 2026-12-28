# frozen_string_literal: true

require 'open3'
require_relative 'model'
require_relative 'native/ir/plan'

module RHDL
  module Sim
    class Unsupported < StandardError; end

    # Builder and runtime selection are independent of source-language dispatch.
    # Applications can use an isolated registry or extend the process default.
    class Backends
      Entry = Struct.new(:builder, :capabilities, :targets, :profiles)
      attr_reader :entries

      def initialize
        @entries = {}.freeze
        @lock = Mutex.new
      end

      def register(name, builder, capabilities:, targets: [RUBY_PLATFORM], profiles: ['hw-comb-seq-1'])
        unless builder.respond_to?(:build) && builder.respond_to?(:open)
          raise ArgumentError, 'A backend implements build and open'
        end
        name = name.to_sym
        @lock.synchronize do
          raise ArgumentError, "Backend already registered #{name}" if @entries.key?(name)

          entry = Entry.new(builder, capabilities.map(&:to_sym).uniq.freeze, targets.dup.freeze, profiles.dup.freeze)
          @entries = @entries.merge(name => entry.freeze).freeze
        end
        self
      end

      def fetch(name)
        @entries.fetch(name.to_sym) { raise ArgumentError, "Unknown backend #{name}" }
      end

      def build(design, backend:, target: RUBY_PLATFORM, **options)
        entry = fetch(backend)
        raise Unsupported, "#{backend} target #{target}" unless entry.targets.include?(target)
        raise Unsupported, "#{backend} profile #{design.class::PROFILE}" unless entry.profiles.include?(design.class::PROFILE)

        model = entry.builder.build(design.executable!, target: target, **options)
        # Plugins may return an in-memory handle. A persisted model carries
        # enough identity to detect a stale cache before loading native code.
        if model.is_a?(Model)
          raise ArgumentError, 'Wrong model backend' unless model.backend == backend.to_sym
          raise ArgumentError, 'Wrong model target' unless model.manifest.fetch('target') == target
          unless model.manifest.fetch('fingerprint') == design.fingerprint && model.manifest.fetch('top') == design.top_name
            raise ArgumentError, 'Wrong design returned by backend'
          end
        end
        model
      end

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
          files = %w[native/ir/plan_encoder.rb native/ir/plan.rb ../codegen/circt/typed_view.rb
                     ../codegen/circt/typed_memory.rb ../codegen/circt/flat_names.rb
                     ../codegen/circt/ir.rb ../codegen/circt/host.rb]
          sources = files.map { |file| File.expand_path(file, __dir__) } + Codegen::CIRCT::Host::SOURCES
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

          require_relative 'native/ir/simulator'
          plan = Native::IR::Plan.load(File.binread(model.path), model_id: model.model_id)
          Native::IR::Simulator.new(plan, backend: @backend)
        end
      end

      def self.default
        @default ||= new.tap do |registry|
          %i[interpreter jit compiler].each do |name|
            targets = [RUBY_PLATFORM]
            targets << 'wasm32-unknown-unknown' unless name == :jit
            registry.register(name, Rust.new(name), targets: targets, capabilities: Rust::CAPABILITIES)
          end
          require_relative 'native/rtl_builder'
          %i[arcilator verilator].each do |name|
            registry.register(name, Native::RTLBuilder.new(name), capabilities: %i[signals])
          end
        end
      end
    end

    class Session
      attr_reader :backend, :cycle, :capabilities, :model

      def self.open(input, backend: nil, registry: Backends.default, **options)
        if input.is_a?(Model)
          raise ArgumentError, 'Build options on prebuilt model' unless options.empty?
          raise ArgumentError, 'Wrong model backend' if backend && backend.to_sym != input.backend

          backend = input.backend
          model = input.verify!
        else
          raise ArgumentError, 'Select a simulation backend' unless backend

          model = registry.build(input, backend: backend, **options)
        end
        entry = registry.fetch(backend)
        session = new(backend.to_sym, entry, model)
        return session unless block_given?

        begin
          yield session
        ensure
          session.close
        end
      end

      def initialize(backend, entry, model)
        @backend = backend
        @model = model
        @capabilities = if model.is_a?(Model)
                          manifest = model.manifest
                          raise Unsupported, "#{backend} profile #{manifest['profile']}" unless entry.profiles.include?(manifest['profile'])
                          raise Unsupported, "#{backend} target #{manifest['target']}" unless entry.targets.include?(manifest['target'])

                          @inputs = manifest.fetch('ports').select { |p| p.fetch('direction') == 'in' }
                                            .to_h { |p| [p.fetch('name'), true] }.freeze
                          (entry.capabilities & manifest.fetch('capabilities').map(&:to_sym)).freeze
                        else
                          entry.capabilities
                        end
        @cycle = 0
        @runtime = entry.builder.open(model)
      end
      private_class_method :new

      def close
        return false unless @runtime

        runtime = @runtime
        @runtime = nil
        runtime.close
        true
      end

      def poke(name, value)
        signal!(name)
        if (@inputs && !@inputs.key?(name.to_s)) || @runtime.poke(name.to_s, value) == false
          raise ArgumentError, "Cannot drive #{name}"
        end

        self
      end

      def peek(name)
        signal!(name)
        @runtime.peek(name.to_s)
      end

      def expect(name, value)
        actual = peek(name)
        unless value == actual
          message = "#{backend} cycle=#{cycle} clock=#{@clock || 'manual'} #{name} expected=#{value} actual=#{actual}"
          if model.is_a?(Model)
            model.origins(name).each { |loc| message << " #{loc['file']}:#{loc['line']}" }
          end
          raise message
        end
        self
      end

      def evaluate
        check!(:signals)
        @runtime.evaluate
        @runtime.trace_capture if @tracing
        self
      end

      # Commit all pending rising edges together. The engines sample old
      # state, commit registers and memory writes, then settle the outputs.
      def commit
        check!(:signals)
        @runtime.tick
        @runtime.trace_capture if @tracing
        @cycle += 1
        self
      end

      def step(*clocks)
        raise ArgumentError, 'At least one clock is required' if clocks.empty?

        @clock = clocks.join(',')
        clocks.each { |clock| poke(clock, 0) }
        evaluate
        clocks.each { |clock| poke(clock, 1) }
        commit
      end

      def reset(pin, clock:, active_low: false, cycles: 1)
        raise ArgumentError, 'Invalid reset duration' unless cycles.positive?

        poke(pin, active_low ? 0 : 1)
        cycles.times { step(*Array(clock)) }
        poke(pin, active_low ? 1 : 0)
        evaluate
      end

      def trace
        check!(:trace)
        raise IOError, 'Already tracing' if @tracing

        @runtime.trace_clear
        @runtime.trace_all_signals
        raise IOError, 'Could not start tracing' unless @runtime.trace_start

        @tracing = true
        return self unless block_given?

        begin
          yield self
        ensure
          stop_trace if @tracing && @runtime
        end
        @runtime.trace_to_vcd
      end

      def finish_trace
        check!(:trace)
        raise IOError, 'Session is not tracing' unless @tracing

        stop_trace
        @runtime.trace_to_vcd
      end

      def checkpoint
        check!(:checkpoint)
        @runtime.checkpoint
      end

      def restore(data)
        check!(:checkpoint)
        @runtime.restore(data)
      end

      private

      def stop_trace
        @runtime.trace_stop
        @tracing = false
      end

      def signal!(name)
        check!(:signals)
        raise ArgumentError, "Unknown #{backend} signal #{name}" unless @runtime.has_signal?(name.to_s)
      end

      def check!(feature)
        raise IOError, 'Closed simulation session' unless @runtime
        raise Unsupported, "#{backend} does not support #{feature}" unless capabilities.include?(feature)
      end
    end
  end
end
