# frozen_string_literal: true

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

        entry.builder.build(design.executable!, target: target, **options)
      end

      class Rust
        def initialize(backend)
          @backend = backend
        end

        def build(design, target:, cache: nil)
          tools = { plan: Native::IR::Plan::VERSION, lowering: lowering_digest }
          Model.build(design, backend: @backend, file: 'model.rhdp', target: target, tools: tools, cache: cache) do |path, _, id|
            plan = Native::IR::Plan.compile(design, backend: @backend, target: target, model_id: id)
            File.binwrite(path, plan.bytes)
          end
        end

        def lowering_digest
          files = %w[native/ir/plan_encoder.rb ../codegen/circt/typed_view.rb ../codegen/circt/typed_memory.rb]
          Digest::SHA256.hexdigest(files.map { |f| Digest::SHA256.file(File.expand_path(f, __dir__)).digest }.join)
        end

        def open(model)
          require_relative 'native/ir/simulator'
          plan = Native::IR::Plan.load(File.binread(model.path), model_id: model.model_id)
          Native::IR::Simulator.new(plan, backend: @backend)
        end
      end

      def self.default
        @default ||= new.tap do |registry|
          %i[interpreter jit compiler].each do |name|
            registry.register(name, Rust.new(name), capabilities: %i[signals trace internal_probes])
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
        @capabilities = entry.capabilities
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
        raise ArgumentError, "Cannot drive #{name}" if @runtime.poke(name.to_s, value) == false

        self
      end

      def peek(name)
        signal!(name)
        @runtime.peek(name.to_s)
      end

      def expect(name, value)
        actual = peek(name)
        unless value == actual
          raise "#{backend} cycle=#{cycle} clock=#{@clock || 'manual'} #{name} expected=#{value} actual=#{actual}"
        end
        self
      end

      def evaluate
        check!(:signals)
        @runtime.evaluate
        self
      end

      # Commit all pending rising edges together. The engines sample old
      # state, commit registers and memory writes, then settle the outputs.
      def commit
        check!(:signals)
        @runtime.tick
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
        @runtime.trace_all_signals
        @runtime.trace_start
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
