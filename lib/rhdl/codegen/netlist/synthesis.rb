# frozen_string_literal: true

require_relative '../circt/typed_view'
require_relative '../circt/design'

module RHDL
  module Codegen
    module Netlist
      # Backend-private view of the Synth netlist. CIRCT chooses the logic
      # network. The lane runtime owns state cells, addressed storage and
      # wiring across the existing Ruby test bench.
      class Synthesis < CIRCT::TypedView
        AndInverter = Struct.new(:inputs, :inverted, :width)
        AGGREGATES = %w[hw.array_get hw.array_create hw.array_concat hw.aggregate_constant].freeze

        def self.lower(design)
          design.executable!
          definitions = design.hierarchy
          # The bit-lowering pass expects a DAG of integer operations. Leave
          # array update muxes and transparent feedback loops as cell inputs.
          cells = definitions.values.any? do |mod|
            mod.operations.any? { |op| state_mux?(op) }
          end
          legal = cells ? AGGREGATES + ['comb.mux'] : AGGREGATES
          passes = ["--convert-comb-to-synth=additional-legal-ops=#{legal.join(',')}"]
          passes << '--synth-lower-word-to-bits' unless cells
          passes << '--synth-lower-variadic'
          passes << '--synth-structural-hash' unless cells
          input = CIRCT::Host.run('synth-input', design.bytecode, *definitions.keys)
          tool = CIRCT::Verifier.require_tool!('circt-opt')
          bytes, err, status = Open3.capture3(tool, *passes, *CIRCT::Verifier::FLAGS, stdin_data: input, binmode: true)
          raise ArgumentError, "CIRCT Synth failed for #{design.top_name}\n#{err}" unless status.success?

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
            unless bits.length == op.operands.size && bits.size.between?(1, 2)
              unsupported(op, 'invalid AND-inverter fan-in')
            end
            return AndInverter.new(op.operands.map { |id| value(id) }, bits, op.results.first.width)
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
