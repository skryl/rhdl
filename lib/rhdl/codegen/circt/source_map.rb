# frozen_string_literal: true

require_relative 'flat_names'

module RHDL
  module Codegen
    module CIRCT
      # Index definitions once and map physical probe paths to operation IDs.
      # File names embedded in MLIR are labels, never paths to read or execute.
      class SourceMap
        VERSION = 1
        EMPTY = [].freeze

        def initialize(hierarchy, top, fingerprint, files)
          @operations = {}
          @origins = {}
          @signals = {}
          hierarchy.each_value do |mod|
            mod.operations.each_with_index do |op, i|
              id = "#{mod.name}/#{i}"
              spans = op.origins.reject { |span| span.file == '<stdin>' }.uniq
              @origins[id] = spans.freeze
              @operations[id] = {
                'kind' => op.name, 'operands' => op.operands,
                'results' => op.results.map { |result| [result.id, result.type, result.width] },
                'origins' => spans.map { |span| span.to_h.transform_keys(&:to_s) }
              }
            end
          end
          index(hierarchy, top, FlatNames.build(hierarchy, top))
          resolve_aliases
          @data = immutable('version' => VERSION, 'fingerprint' => fingerprint, 'top' => top,
                            'files' => files, 'operations' => @operations, 'signals' => @signals)
          @origins.freeze
          freeze
        end

        def resolve(signal)
          @signals.fetch(signal.to_s, EMPTY).flat_map { |id| @origins.fetch(id, EMPTY) }.uniq
        end

        def to_h
          @data
        end

        # Hints can introduce a wire name for an existing mux. They cannot
        # alter operands, register controls, priority, widths or expressions.
        def verified_names(map)
          return {} unless map.is_a?(Hash) && map['hints'].is_a?(Array) && map['operations'].is_a?(Hash)
          return {} unless %w[version fingerprint top files].all? { |key| map[key] == @data[key] }

          result = {}
          hints = map['hints'].select { |h| h.is_a?(Hash) }
          hints.group_by { |h| h['operation'] }.each do |id, candidates|
            next unless candidates.size == 1 && @operations[id] && @operations[id]['kind'] == 'comb.mux'
            next unless map['operations'][id] == @operations[id]

            name = candidates.first['name']
            next unless name.is_a?(String) && name.match?(/\A[a-z][a-z0-9_]{0,127}\z/)
            next if %w[if then else end class module def do while return true false nil self].include?(name)

            result[id] = name.dup.freeze
          end
          result.freeze
        end

        private

        # Build the signal edges before resolving aliases. Graph regions can
        # legally use a value before its definition and feed back through state.
        def index(hierarchy, name, scope)
          mod = hierarchy.fetch(name)
          inputs, outputs = mod.ports.partition { |p| p.direction == :in }
          ids = inputs.each_with_index.to_h { |port, i| [i, scope.labels.fetch(port.name)] }
          mod.operations.each_with_index do |op, i|
            if op.name == 'hw.instance'
              child = hierarchy.fetch(op.attributes.fetch('moduleName'))
              nested = scope.children.fetch(op)
              ports = child.ports.select { |p| p.direction == :out }
              ports.zip(op.results).each do |port, result|
                ids[result.id] = nested.labels.fetch(port.name)
              end
              next
            end
            source = ["#{name}/#{i}"]
            op.results.each { |r| ids[r.id] = source }
            [scope.storage[op], scope.probes[op]].compact.each do |label|
              @signals[scope.labels.fetch(label)] = source
            end
          end
          scope.children.each do |op, nested|
            child = op.attributes.fetch('moduleName')
            pins = hierarchy.fetch(child).ports.select { |p| p.direction == :in }
            pins.zip(op.operands).each do |port, value|
              @signals[nested.labels.fetch(port.name)] = ids.fetch(value, EMPTY)
            end
            index(hierarchy, child, nested)
          end
          output = mod.operations.find { |op| op.name == 'hw.output' }
          return unless output

          outputs.zip(output.operands).each do |port, value|
            @signals[scope.labels.fetch(port.name)] = ids.fetch(value, EMPTY)
          end
        end

        def resolve_aliases
          @signals.each_key do |signal|
            next unless @signals[signal].is_a?(String)

            path = []
            source = signal
            while source.is_a?(String) && @signals.key?(source)
              path << source
              # A closed loop of aliases has no originating operation.
              target = @signals[source]
              @signals[source] = EMPTY
              source = target
            end
            source = EMPTY if source.is_a?(String)
            path.each { |name| @signals[name] = source }
          end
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
end
