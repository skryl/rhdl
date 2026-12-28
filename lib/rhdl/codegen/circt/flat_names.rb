# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # A port named u__y and port y on instance u are distinct signals.
      # Reserve source names before assigning suffixes so either can coexist
      # with a real u__y_2. The source map uses the same instance scopes.
      class FlatNames
        attr_reader :prefix, :children, :labels

        def self.build(hierarchy, top, prefix: '')
          root = new(prefix)
          conflicts = []
          root.reserve(hierarchy, top, conflicts)
          conflicts.each { |scope, label| scope.labels[label] = scope.fresh(label) }
          root
        end

        def initialize(prefix, taken = {})
          @prefix = prefix
          @taken = taken
          @labels = {}
          @children = {}.compare_by_identity
          @allocated = {}
        end

        def reserve(hierarchy, name, conflicts)
          mod = hierarchy.fetch(name)
          mod.ports.each { |port| claim(port.name, conflicts) }
          mod.operations.each do |op|
            next if op.name == 'hw.instance'

            claim(op.attributes['name'], conflicts)
            claim(op.attributes['rhdl.memory'], conflicts)
            op.origins.each { |span| claim(span.name.delete_prefix('rhdl.'), conflicts) unless span.name.empty? }
          end
          mod.instances.each do |op|
            path = "#{@prefix}#{op.attributes.fetch('instanceName')}__"
            child = @children[op] = self.class.new(path, @taken)
            child.reserve(hierarchy, op.attributes.fetch('moduleName'), conflicts)
          end
        end

        def allocated?(label)
          @allocated.key?(label)
        end

        def allocate(label)
          label = label.to_s
          name = @labels[label] unless allocated?(label)
          name ||= fresh(label)
          @allocated[label] = true
          @allocated[name.delete_prefix(@prefix)] = true
          name
        end

        def fresh(label)
          base = "#{@prefix}#{label}"
          name = base
          suffix = 1
          while @taken.key?(name)
            suffix += 1
            name = "#{base}_#{suffix}"
          end
          @taken[name] = true
          name
        end

        private

        def claim(label, conflicts)
          return if label.nil? || @labels.key?(label)

          name = "#{@prefix}#{label}"
          if @taken.key?(name)
            @labels[label] = nil
            conflicts << [self, label]
          else
            @taken[name] = true
            @labels[label] = name
          end
        end
      end
    end
  end
end
