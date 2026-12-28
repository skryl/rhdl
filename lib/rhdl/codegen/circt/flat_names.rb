# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # A port named u__y and port y on instance u are distinct signals.
      # Reserve source names before assigning suffixes so either can coexist
      # with a real u__y_2. The source map uses the same instance scopes.
      class FlatNames
        REGISTERS = %w[seq.compreg seq.compreg.ce seq.firreg].freeze
        attr_reader :prefix, :children, :labels, :storage, :probes, :state_outputs

        def self.build(hierarchy, top, prefix: '', local: false)
          root = new(prefix)
          conflicts = []
          aliases = []
          root.reserve(hierarchy, top, conflicts, aliases, local: local)
          conflicts.each { |scope, label| scope.labels[label] = scope.fresh(label) }
          aliases.each { |labels, key, port| labels[key] = labels.fetch(port) }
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
          @state_outputs = {}
        end

        def reserve(hierarchy, name, conflicts, aliases, local: false)
          mod = hierarchy.fetch(name)
          reserve_labels(mod)
          folded = local || @prefix.empty? ? {} : folded_registers(mod)
          @labels.each_key do |label|
            if folded.key?(label)
              aliases << [@labels, label, folded.fetch(label)]
            else
              claim(label, conflicts)
            end
          end
          return if local

          mod.instances.each do |op|
            path = "#{@prefix}#{op.attributes.fetch('instanceName')}__"
            child = @children[op] = self.class.new(path, @taken, @suffixes)
            child.reserve(hierarchy, op.attributes.fetch('moduleName'), conflicts, aliases)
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

        def reserved?(label)
          @taken.key?("#{@prefix}#{label}")
        end

        def storage_name(op)
          label = @storage[op]
          label ? @labels.fetch(label) : fresh(yield)
        end

        # A compiler-created helper can never consume a reserved user name.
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

        # The hierarchical projection uses these same local labels. A
        # schematic must never infer wire identity from its traversal order.
        def reserve_labels(mod)
          mod.ports.each { |port| @labels[port.name] = nil }
          duplicates = []
          candidates = {}
          mod.operations.each do |op|
            next unless op.results.one? && op.name != 'hw.instance'

            probe = self.class.probe_label(op)
            if probe && op.results.first.depth.zero? && op.name != 'seq.firmem'
              candidates[probe] = candidates.key?(probe) ? nil : op
            end
            label = storage_label(op, probe)
            next if label.to_s.empty?

            if @labels.key?(label)
              duplicates << [op, label]
            else
              @storage[op] = label
              @labels[label] = nil
            end
          end
          candidates.each do |label, op|
            next if !op || @labels.key?(label)

            @probes[op] = label
            @labels[label] = nil
          end
          # A wire may legally shadow a port or another wire. Preserve all
          # explicit labels, including any that already have numeric suffixes.
          suffix = Hash.new(1)
          duplicates.each do |op, base|
            begin
              suffix[base] += 1
              label = "#{base}_#{suffix[base]}"
            end while @labels.key?(label)
            @storage[op] = label
            @labels[label] = nil
          end
        end

        # A debugger or a boot ROM can write a child's registered output.
        # Bind its storage to the first matching pin driven by that exact SSA
        # result. Additional outputs, slices and muxes stay independent nets.
        def folded_registers(mod)
          output = mod.operations.find { |op| op.name == 'hw.output' }
          return {} unless output

          registers = {}
          @storage.each_key do |op|
            next unless REGISTERS.include?(op.name) && op.results.first.depth.zero?

            registers[op.results.first.id] = op
          end
          aliases = {}
          outputs = mod.ports.select { |port| port.direction == :out }
          outputs.zip(output.operands).each do |port, id|
            reg = registers[id]
            next unless reg

            name = reg.attributes['name']
            next unless name == port.name || name == "#{port.name}_q"

            @state_outputs[port.name] = id
            aliases[@storage.fetch(reg)] = port.name
            registers.delete(id)
          end
          aliases
        end

        def storage_label(op, probe)
          name = op.attributes['name']
          if op.results.first.depth.positive? || op.name == 'seq.firmem'
            return op.attributes['rhdl.memory'] || name
          end
          return name || "wire_#{op.results.first.id}" if op.name == 'hw.wire'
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
