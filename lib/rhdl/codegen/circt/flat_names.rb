# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # A port named u__y and port y on instance u are distinct signals.
      # Reserve source names before assigning suffixes so either can coexist
      # with a real u__y_2. The source map uses the same instance scopes.
      class FlatNames
        REGISTERS = %w[seq.compreg seq.compreg.ce seq.firreg].freeze
        attr_reader :prefix, :children, :labels, :storage, :probes

        def self.build(hierarchy, top, prefix: '')
          root = new(prefix)
          conflicts = []
          root.reserve(hierarchy, top, conflicts)
          conflicts.each { |scope, label| scope.labels[label] = scope.fresh(label) }
          root
        end

        def initialize(prefix, taken = {}, suffixes = {})
          @prefix = prefix
          @taken = taken
          @suffixes = suffixes
          @labels = {}
          @children = {}.compare_by_identity
          @storage = {}.compare_by_identity
          @probes = {}.compare_by_identity
          @allocated = {}
        end

        def reserve(hierarchy, name, conflicts)
          mod = hierarchy.fetch(name)
          mod.ports.each { |port| claim(port.name, conflicts) }
          duplicates = []
          candidates = {}
          mod.operations.each do |op|
            next unless op.results.one? && op.name != 'hw.instance'

            probe = self.class.probe_label(op)
            candidates[probe] = candidates.key?(probe) ? nil : op if probe
            label = storage_label(op, probe)
            next if label.to_s.empty?

            if @labels.key?(label)
              duplicates << [op, label]
            else
              @storage[op] = label
              claim(label, conflicts)
            end
          end
          candidates.each do |label, op|
            next if !op || @labels.key?(label)

            @probes[op] = label
            claim(label, conflicts)
          end
          # A named wire may legally shadow a port or another wire. Bind the
          # result by operation identity, independent of SSA traversal order.
          suffix = Hash.new(1)
          duplicates.each do |op, base|
            begin
              suffix[base] += 1
              label = "#{base}_#{suffix[base]}"
            end while @labels.key?(label)
            @storage[op] = label
            claim(label, conflicts)
          end
          mod.instances.each do |op|
            path = "#{@prefix}#{op.attributes.fetch('instanceName')}__"
            child = @children[op] = self.class.new(path, @taken, @suffixes)
            child.reserve(hierarchy, op.attributes.fetch('moduleName'), conflicts)
          end
        end

        # Plain MLIR NameLoc entries remain source metadata. Only explicit,
        # unambiguous RHDL names on individual results expose a live probe.
        def self.probe_label(op)
          return if op.origins.empty?

          names = op.origins.map(&:name).uniq
          return unless names.one? && names.first.match?(/\Arhdl\.[a-zA-Z_][a-zA-Z0-9_]*\z/)

          names.first.delete_prefix('rhdl.')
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
          if @taken.key?(base)
            suffix = @suffixes.fetch(base, 1)
            begin
              suffix += 1
              name = "#{base}_#{suffix}"
            end while @taken.key?(name)
            @suffixes[base] = suffix
          end
          @taken[name] = true
          name
        end

        private

        def storage_label(op, probe)
          name = op.attributes['name']
          if op.results.first.depth.positive? || op.name == 'seq.firmem'
            return op.attributes['rhdl.memory'] || name
          end
          return name if op.name == 'hw.wire'
          return unless REGISTERS.include?(op.name)

          # Make the actual register visible before the first evaluation.
          return probe if probe && name == "#{probe}_q" && !@labels.key?(probe)

          name
        end

        def claim(label, conflicts)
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
