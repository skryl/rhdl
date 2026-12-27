# frozen_string_literal: true

require_relative 'design'
require_relative 'tooling'
require 'tmpdir'

module RHDL
  module Codegen
    module CIRCT
      class FrontendError < ArgumentError; end

      # An external emitter need only return a String containing HW MLIR or
      # bytecode. For richer provenance return an Emission with the same data.
      class Compiler
        Emission = Struct.new(:mlir, :top, :files, :provenance, :hints, keyword_init: true)

        def initialize
          @emitters = {}
          register(:ruby) do |component, top:, **options|
            if component.is_a?(Class)
              component.to_circt_design(top_name: top, **options)
            else
              raise FrontendError, 'An elaborated instance has fixed parameters' unless options.empty?

              Design.from_instance(component, top_name: top)
            end
          end
          register(:mlir) { |mlir, top:| Emission.new(mlir: mlir, top: top) }
          %i[verilog systemverilog].each { |name| register(name, &method(:verilog)) }
          %i[vhdl mixed].each { |name| register(name, &method(:mixed)) }
        end

        def register(name, &emitter)
          raise ArgumentError, 'A frontend must emit MLIR' unless emitter
          raise ArgumentError, "Frontend already registered #{name}" if @emitters.key?(name.to_sym)

          @emitters[name.to_sym] = emitter
          self
        end

        def compile(input, frontend:, top: nil, **options)
          emitter = @emitters.fetch(frontend.to_sym) { raise FrontendError, "Unknown frontend #{frontend}" }
          result = emitter.call(input, top: top, **options)
          return result if result.is_a?(Design)

          result = Emission.new(mlir: result) if result.is_a?(String)
          unless result.is_a?(Emission) && result.mlir.is_a?(String)
            raise FrontendError, "Expected MLIR text or bytecode from #{frontend}"
          end
          Design.from_mlir(result.mlir, top: top || result.top, emission: result)
        end

        private

        def verilog(path, top:, tool_args: [], out_dir: nil, wired_or: [])
          return Dir.mktmpdir('rhdl-sv') { |dir| verilog(path, top: top, tool_args: tool_args, out_dir: dir, wired_or: wired_or) } unless out_dir

          FileUtils.mkdir_p(out_dir)
          mlir = File.join(out_dir, 'frontend.mlir')
          args = ['--mlir-print-debuginfo', *tool_args]
          args.unshift("--top=#{top}") if top && args.none? { |a| a.start_with?('--top=') }
          result = Tooling.verilog_to_circt_mlir(verilog_path: path, out_path: mlir, extra_args: args)
          raise FrontendError, "circt-verilog failed\n#{result[:stderr]}" unless result[:success]

          text = File.read(mlir)
          passes = []
          if text.include?('llhd.')
            # Hoisting exposes individual writes to packed fields. Recombine
            # them before promoting the resulting whole-signal drives.
            passes = Tooling::DEFAULT_ARC_INPUT_SYNTAX_CLEANUP_PASSES +
                     %w[--llhd-combine-drives --llhd-sig2reg --canonicalize --llhd-deseq --llhd-sig2reg --canonicalize]
            text, err, status = Open3.capture3(Verifier.require_tool!('circt-opt'), *passes,
                                               '--mlir-print-debuginfo', mlir)
            raise FrontendError, "CIRCT normalization failed\n#{err}" unless status.success?
            if text.include?('llhd.')
              text = Host.normalize_signals(text, wired_or: wired_or)
              passes += ['resolve-signals']
            end
          end
          Emission.new(mlir: text, top: top, files: [File.expand_path(path)],
                       provenance: { command: result[:command], passes: passes, wired_or: wired_or })
        end

        def mixed(path, top:, out_dir: nil, tool_args: [], wired_or: [])
          require_relative 'mixed_sources'
          return Dir.mktmpdir('rhdl-mixed') { |dir| mixed(path, top: top, out_dir: dir, tool_args: tool_args, wired_or: wired_or) } unless out_dir

          manifest = MixedStaging::SUPPORTED_MIXED_MANIFEST_EXTENSIONS.include?(File.extname(path).downcase)
          source = manifest ? { manifest: path } : { input: path }
          stage = MixedSources.new(top: top, **source).stage(out_dir: out_dir)
          result = verilog(stage.fetch(:pure_verilog_entry_path), top: top || stage[:top_name],
                           tool_args: [*tool_args, *stage[:tool_args]], out_dir: out_dir, wired_or: wired_or)
          result.files = stage[:provenance].fetch(:source_files).map { |entry| entry.fetch(:path) }
          result.provenance = result.provenance.merge(stage.fetch(:provenance))
          result
        end
      end
    end
  end
end
