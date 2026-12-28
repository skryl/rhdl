# frozen_string_literal: true

require 'rhdl/codegen/circt/typed_view'
require 'rhdl/codegen/circt/design'

module RHDL
  module Codegen
    module Netlist
      # Backend-private view of the Synth netlist. CIRCT chooses the logic
      # network. The lane runtime owns state cells, addressed storage and
      # wiring across the existing Ruby test bench.
      class Synthesis < CIRCT::TypedView
        Ops = CIRCT::IR
        AndInverter = Struct.new(:inputs, :inverted, :width)
        # Native single-bit cells preserve the public structure exports.
        # Arithmetic and comparisons still go through full AIG synthesis.
        PRIMITIVES = %w[comb.and comb.xor comb.or comb.mux].freeze
        AGGREGATES = %w[hw.array_get hw.array_create hw.array_concat hw.aggregate_constant].freeze

        def self.lower(design)
          design.executable!
          definitions = design.hierarchy
          # The bit-lowering pass expects a DAG of integer operations. Leave
          # array update muxes and transparent feedback loops as cell inputs.
          cells = definitions.values.any? do |mod|
            mod.operations.any? { |op| state_mux?(op) }
          end
          primitive = definitions.values.all? do |mod|
            mod.operations.all? { |op| !op.name.start_with?('comb.') || PRIMITIVES.include?(op.name) }
          end
          legal = AGGREGATES.dup
          legal << 'comb.mux' if cells || primitive
          legal.concat(%w[comb.or comb.xor]) if primitive
          passes = ["--convert-comb-to-synth=additional-legal-ops=#{legal.join(',')}"]
          passes << '--synth-lower-word-to-bits' unless cells || primitive
          passes.concat(%w[--synth-lower-variadic --synth-structural-hash]) unless cells
          input = CIRCT::Host.run('synth-input', design.bytecode, *definitions.keys)
          tool = CIRCT::Verifier.require_tool!('circt-opt')
          bytes, err, status = Open3.capture3(tool, *passes, *CIRCT::Verifier::FLAGS, stdin_data: input, binmode: true)
          raise ArgumentError, "CIRCT Synth failed for #{design.top_name}\n#{err.force_encoding(Encoding::UTF_8).scrub}" unless status.success?

          new(CIRCT::Host.read(bytes), design.top_name).build
        end

        def self.state_mux?(op)
          op.name == 'comb.mux' && (op.results.first.depth.positive? || op.operands.include?(op.results.first.id))
        end

        def build
          super
          @feedback&.each { |op, target| drive(target.name, expression(op)) }
          @model
        end

        private

        def declare(op)
          if self.class.state_mux?(op) && op.results.first.depth.zero?
            result = op.results.first
            target = net("latch_#{result.id}", result.width)
            (@feedback ||= []) << [op, target]
            @values[result.id] = target
          else
            super
          end
        end

        def expression(op)
          if op.name == 'synth.aig.and_inv'
            bits = op.attributes.fetch('inverted')
            unless bits.length == op.operands.size && !bits.empty?
              unsupported(op, 'invalid AND-inverter fan-in')
            end
            return AndInverter.new(op.operands.map { |id| value(id) }, bits, op.results.first.width)
          end

          if %w[comb.or comb.xor].include?(op.name)
            args = op.operands.map { |id| value(id) }
            width = op.results.first.width
            if op.name == 'comb.xor' && args.size == 2
              mask = args.find { |a| a.is_a?(Ops::Literal) && a.value == (1 << width) - 1 }
              return Ops::UnaryOp.new(op: :~, operand: args.find { |a| !a.equal?(mask) } || mask, width: width) if mask
            end
            return args.reduce { |a, b| Ops::BinaryOp.new(op: BINARY.fetch(op.name), left: a, right: b, width: width) }
          end

          if op.name.start_with?('comb.') && !%w[comb.extract comb.concat comb.replicate comb.mux].include?(op.name)
            unsupported(op, 'unconverted operation after CIRCT Synth')
          end
          super
        end
      end
    end
  end
end
