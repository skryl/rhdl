# frozen_string_literal: true

require 'json'
require_relative 'host'
require_relative 'source_map'

module RHDL
  module Codegen
    module CIRCT
      # An immutable verified translation unit. A selected hierarchy and its
      # backend-specific projections share the same unmodified bytecode.
      class Design
        # Reuse a verified design across consumers only when re-elaboration
        # produced the identical operation graph and source selections. Never
        # cache by class alone: DSL blocks can close over mutable state.
        MAX_ENTRIES = 16
        MAX_CACHE_BYTES = 8 * 1024 * 1024
        @cache = {}
        @cache_bytes = 0
        @cache_lock = Mutex.new
        # Flat views are immutable. The registry must not keep a discarded
        # design alive or confuse an independently constructed graph for one.
        PROJECTIONS = ObjectSpace::WeakMap.new
        PROJECTION_LOCK = Mutex.new
        private_constant :PROJECTIONS, :PROJECTION_LOCK
        PROFILE = 'hw-comb-seq-1'
        private_class_method :new

        attr_reader :mlir, :top_mlir, :fingerprint, :source_map, :component_names, :provenance,
                    :external_state_modules, :bytecode, :top_name

        # A verified library can have several independent roots. Preserve
        # its typed definitions for inspection without inventing a top or
        # asking an assembly reader to interpret an already verified unit.
        class TopSelectionError < ArgumentError
          def initialize(source, definitions, missing: nil, roots: [])
            super(missing ? "Unknown CIRCT top #{missing}" : "Expected a single top module, candidates [#{roots.sort.join(', ')}]")
            @missing = missing
            @source = source
            @definitions = definitions
          end

          def report
            report = ImportResult.from_library(@source, @definitions)
            if @missing
              report.diagnostics << Diagnostic.new(
                severity: :error, message: "Top module '#{@missing}' not found in CIRCT package", op: 'import.closure'
              )
            end
            report
          end
        end

        # The explicit JSON exporter still accepts hand-built node packages.
        # Select and project them through the same verified module as a design.
        def self.runtime_module(input)
          return input.flat if input.is_a?(self)
          return input if PROJECTION_LOCK.synchronize { PROJECTIONS.key?(input) }

          modules = input.respond_to?(:modules) ? Array(input.modules) : [input]
          unless !modules.empty? && modules.all? { |mod| mod.is_a?(IR::ModuleOp) }
            raise ArgumentError, "Unsupported IR object for CIRCT runtime JSON: #{input.class}"
          end
          if input.respond_to?(:success?) && !input.success?
            raise ArgumentError, 'Cannot compile a failed CIRCT import'
          end

          root = root_module(modules)
          raise ArgumentError, 'Expected a single top module in CIRCT package' unless root

          from_mlir(MLIR.generate(modules), top: root.name).flat
        end

        def self.root_module(modules)
          used = modules.flat_map { |mod| mod.instances.map { |inst| inst.module_name.to_s } }.to_set
          roots = modules.reject { |mod| used.include?(mod.name.to_s) }
          roots.first if roots.size == 1
        end
        private_class_method :root_module

        # Keep a report even when the caller requested a partial library or
        # supplied a list of intentionally unbound black boxes. Only verified
        # hardware is eligible for execution and wrapper linking.
        def self.import_mlir(text, top: nil, strict: true, extern_modules: [], &wrapper)
          begin
            design = from_mlir(text, top: top)
          rescue TopSelectionError => library
            return [library.report, nil]
          rescue InvalidModule => error
            raise unless ImportResult.incomplete?(text, error)

            report = ImportResult.compatibility_reader.partial_report(text, error: error, strict: strict, top: top, extern_modules: extern_modules)
            return [report, nil]
          end
          report = ImportResult.from_design(design)
          return [report, nil] if design.hierarchy.values.any?(&:external?)

          [report, wrapper ? design.wrap(&wrapper) : design]
        end

        def self.from_mlir(text, top: nil, emission: nil, hints: nil, &wrapper)
          design = allocate
          design.send(:initialize_verified, text, top, emission, hints)
          wrapper ? design.wrap(&wrapper) : design
        end

        def wrap
          wrapper = yield self
          unless wrapper.is_a?(IR::ModuleOp) && wrapper.instances.any? { |inst| inst.module_name.to_s == top_name }
            raise ArgumentError, "Wrapper must instantiate imported top #{top_name}"
          end

          # A board can also bind a sibling definition in the translation
          # unit. Build its stub from the verified interface without lowering
          # the implementation or pulling unrelated roots into the model.
          declarations = wrapper.instances.map { |inst| inst.module_name.to_s }.uniq.map do |name|
            child = definitions.fetch(name) { raise ArgumentError, "Unknown wrapper dependency #{name}" }
            ports = child.ports.map do |port|
              IR::Port.new(name: port.name, direction: port.direction, width: port.width)
            end
            IR::ModuleOp.new(name: name, ports: ports, nets: [], regs: [], assigns: [], processes: [],
                             parameters: child.attributes.fetch('parameters', {}))
          end
          lookup = MLIR.build_module_lookup(declarations)
          stubs = declarations.map { |mod| MLIR::ModuleEmitter.new(mod).declaration }
          sources = @source_files.dup
          body = MLIR.generate_module(wrapper, module_lookup: lookup, sources: sources)
          linked = Host.link_wrapper(bytecode, (stubs << body).join("\n"))
          result = self.class.allocate
          result.send(:initialize_verified, linked, wrapper.name, nil, @hints,
                      generated: body, sources: sources, provenance: provenance)
          result
        end

        def self.from_instance(component, top_name: nil)
          klass = component.class
          unless klass.respond_to?(:to_circt_design)
            raise ArgumentError, "Unsupported component for CIRCT compilation: #{klass}"
          end

          hierarchy = Elaboration.new(klass, top_name, **Elaboration.capture(component))
          cached_design(hierarchy.build(fresh: false))
        end

        def self.compile(component, top_name: nil, parameters: {}, core_mlir_path: nil, fresh: false, memory_data: {})
          hierarchy = Elaboration.new(component, top_name, parameters: parameters, memory_data: memory_data)
          entries = hierarchy.build(fresh: fresh)
          source = hierarchy.imported_source(core_mlir_path) unless fresh
          return new(entries, source: source) if source

          fresh ? new(entries) : cached_design(entries)
        end

        def self.cached_design(entries)
          key, size = graph_key(entries)
          return new(entries) if !key || size > MAX_CACHE_BYTES

          cached = @cache_lock.synchronize do
            hit = @cache.delete(key)
            @cache[key] = hit if hit
          end
          return cached.first if cached

          design = new(entries)
          size += design.mlir.bytesize
          return design if size > MAX_CACHE_BYTES

          @cache_lock.synchronize do
            return @cache[key].first if @cache.key?(key)

            while @cache.size >= MAX_ENTRIES || @cache_bytes + size > MAX_CACHE_BYTES
              @cache_bytes -= @cache.shift.last.last
            end
            @cache[key] = [design, size]
            @cache_bytes += size
          end
          design
        end

        private_class_method :cached_design

        def self.graph_key(entries)
          # Marshal captures widths, literal defaults, memory images and
          # expression sharing. Its bytes are hashed only and never loaded.
          bytes = Marshal.dump(entries)
          [[Verifier.identity, Digest::SHA256.digest(bytes)], bytes.bytesize]
        rescue TypeError
          # Objects carrying user-defined methods cannot be marshalled.
          nil
        end
        private_class_method :graph_key

        def initialize(entries, source: nil)
          elaborated = entries.map(&:first)
          @component_names = entries.to_h { |mod, class_name| [mod.name.to_s, class_name] }.freeze
          @external_state_modules = entries.filter_map do |mod, _, external|
            mod.name.to_s if external
          end.freeze
          if source
            initialize_verified(source, elaborated.last.name, nil, nil)
            return
          end

          lookup = MLIR.build_module_lookup(elaborated)
          @source_map = {}
          @source_files = {}
          @provenance = {}.freeze
          bodies = entries.map do |mod, _, _, source_root|
            @source_map[mod.name.to_s] = :generated
            MLIR.generate_module(mod, module_lookup: lookup, sources: @source_files, source_root: source_root)
          end
          @top_mlir = bodies.last.freeze
          @mlir = bodies.one? ? @top_mlir : bodies.join("\n\n").freeze
          verified = Verifier.compile(@mlir)
          @fingerprint = verified.fingerprint
          @bytecode = verified.bytecode
          @top_name = elaborated.last.name.to_s.dup.freeze
          @views = {}
          @view_lock = Mutex.new
          freeze_graph(@source_files)
          @source_map.freeze
          @flat = {}
          @flat_lock = Mutex.new
          freeze
        end

        # Ordinary elaboration pays the inspection cost only when a typed
        # consumer asks for it. Direct MLIR uses this same view to select a top.
        def definitions
          @view_lock.synchronize { @views[:definitions] ||= Host.read(bytecode) }
        end

        def top
          typed_modules.last
        end

        def modules
          typed_modules
        end

        def debug_map
          all = hierarchy
          @view_lock.synchronize do
            # Build provenance includes the original input bytes. Operation
            # identities must survive reopening the exact verified bytecode.
            @views[:debug_map] ||= SourceMap.new(all, top_name, Digest::SHA256.hexdigest(bytecode), @source_files)
          end
        end

        # LLHD has event semantics. Only the zero-delay forms the host can
        # prove equivalent are eligible for cycle-based simulation or raising.
        # Preserve the original definitions and source positions for inspection.
        def execution_hierarchy
          all = hierarchy
          @view_lock.synchronize do
            @views[:execution] ||= if all.values.any? { |mod| mod.operations.any? { |op| op.name == 'llhd.sig' } }
                                     source = Host.project(bytecode, all.keys)
                                     normalized = Host.normalize_signals(source)
                                     reachable(Host.read(Verifier.compile(normalized).bytecode), top_name)
                                   else
                                     all
                                   end
          end
        end

        def typed_modules
          all = execution_hierarchy
          names = @hints && all.equal?(hierarchy) ? debug_map.verified_names(@hints) : {}
          @view_lock.synchronize do
            @views[:modules] ||= begin
              require_relative 'typed_view'
              result = all.keys.map { |name| TypedView.new(all, name, local: true, hints: names).build }
              freeze_graph(result)
              result
            end
          end
        end

        def interface
          definitions.fetch(top_name).ports
        end

        def operations
          definitions.fetch(top_name).operations
        end

        def hierarchy
          all = definitions
          @view_lock.synchronize { @views[:hierarchy] ||= reachable(all, top_name) }
        end

        def executable!
          missing = hierarchy.values.select(&:external?).map(&:name)
          raise ArgumentError, "Unbound external modules #{missing.join(', ')}" unless missing.empty?

          self
        end

        def runtime_mlir
          names = hierarchy.keys
          return mlir if names.size == definitions.size

          @view_lock.synchronize { @views[:selected] ||= Host.project(bytecode, names) }
        end

        # Compilation identity is distinct from the translation-unit digest.
        # Include a namespace for the plan ABI and deterministic option order.
        def model_key(backend, target: RUBY_PLATFORM, abi: 1, **options)
          identity = [fingerprint, top_name, PROFILE, Verifier::RELEASE, backend.to_s,
                      target.to_s, abi, canonical_options(options)]
          Digest::SHA256.hexdigest(JSON.generate(identity))
        end

        def flat(prefix: '')
          return project_flat(prefix) unless prefix.empty?

          @flat_lock.synchronize { @flat[:default] ||= project_flat(prefix) }
        end

        def runtime_json(prefix: '', compact_exprs: false)
          RuntimeJSON.dump(flat(prefix: prefix), compact_exprs: compact_exprs)
        end

        def firrtl
          FIRRTL.generate_hierarchy(modules, top_name: top.name)
        end

        private

        def initialize_verified(source, selected, emission, hints, generated: nil, sources: nil, provenance: nil)
          verified = Verifier.compile(source)
          @bytecode = verified.bytecode
          @fingerprint = verified.fingerprint
          @mlir = source.b.start_with?("ML\xefR".b) ? Host.project(bytecode) : source.dup.freeze
          @views = {}
          @view_lock = Mutex.new
          @source_files = sources || Array(emission&.files).to_h { |file| [file.to_s, Digest::SHA256.file(file).hexdigest] }
          freeze_graph(@source_files)
          @provenance = provenance || (emission&.provenance ? JSON.parse(JSON.generate(emission.provenance)) : {})
          freeze_graph(@provenance)
          provided = hints || emission&.hints
          @hints = JSON.parse(JSON.generate(provided)) if provided
          freeze_graph(@hints) if @hints
          all = definitions
          if selected.to_s.empty?
            roots = all.values.reject(&:external?).map(&:name) - all.values.flat_map(&:children)
            unless roots.size == 1
              raise TopSelectionError.new(@mlir, all, roots: roots) if roots.any? || all.values.all?(&:external?)

              raise ArgumentError, 'Expected a single top module, no root found'
            end
            selected = roots.first
          end
          @top_name = selected.to_s.dup.freeze
          raise TopSelectionError.new(@mlir, all, missing: @top_name) unless all.key?(@top_name)
          @top_mlir = generated&.freeze || @mlir
          @source_map = hierarchy.keys.to_h do |name|
            [name, generated && name == top_name ? :generated : :source]
          end.freeze
          @component_names ||= {}.freeze
          @external_state_modules ||= [].freeze
          @flat = {}
          @flat_lock = Mutex.new
          freeze
        end

        def reachable(all, name, done = {}, active = {})
          return if done.key?(name)
          raise ArgumentError, "Recursive CIRCT instance at #{name}" if active[name]

          active[name] = true
          mod = all.fetch(name) { raise ArgumentError, "Unresolved CIRCT module #{name}" }
          mod.children.each { |child| reachable(all, child, done, active) }
          active.delete(name)
          done[name] = mod
          active.empty? ? done.freeze : done
        end

        def canonical_options(value)
          case value
          when Hash
            value.map { |key, item| [key.to_s, canonical_options(item)] }.sort_by(&:first).to_h
          when Array then value.map { |item| canonical_options(item) }
          else value
          end
        end

        # Resolve instance connections directly from typed operation results.
        def project_flat(prefix)
          require_relative 'typed_view'
          mod = TypedView.lower(executable!, prefix: prefix)
          freeze_graph(mod)
          PROJECTION_LOCK.synchronize { PROJECTIONS[mod] = true }
          mod
        end

        def freeze_graph(node)
          return if node.frozen?

          node.freeze
          case node
          when Array then node.each { |value| freeze_graph(value) }
          when Hash then node.each_value { |value| freeze_graph(value) }
          when String, Range then nil
          else
            node.instance_variables.each { |name| freeze_graph(node.instance_variable_get(name)) }
          end
        end

        # Each definition is elaborated once for a complete parameter binding.
        # Assign symbols after discovery to keep names independent of which
        # specialization happened to be encountered first.
        class Elaboration
          Definition = Struct.new(:component, :parameters, :children, :name, :memory_data)

          # Capture declared instances only. A simulation may also have
          # helper objects that are not part of the hardware hierarchy.
          def self.capture(instance)
            klass = instance.class
            parameters = instance.parameter_values
            memories = instance.instance_variable_get(:@_memory_arrays) || {}
            children = instance.instance_variable_get(:@subcomponents) || {}
            bindings = {}
            klass._instance_defs.each do |decl|
              name = decl.fetch(:name)
              bindings[name] = capture(children.fetch(name)) if children.key?(name)
            end
            { parameters: parameters, memory_data: memories.transform_values(&:dup), child_bindings: bindings }
          end

          def initialize(component, top_name, **bindings)
            @definitions = {}
            @active = {}
            @root = visit(component, top_name, **bindings)
            assign_names
          end

          # Reuse requires the exact file and unchanged declarations for
          # every reachable child. CIRCT selects symbols and prints the
          # complete scope, including aliases and attributes on the module.
          def imported_source(path)
            return unless path && File.file?(path)

            digests = @definitions.values.map do |definition|
              return if definition.memory_data.any?

              definition.component.imported_circt_source_digest(top_name: definition.name,
                                                                parameters: definition.parameters)
            end.uniq
            return unless digests.length == 1 && digests.first

            input = File.binread(path)
            return unless Digest::SHA256.hexdigest(input) == digests.first

            original = Design.from_mlir(input, top: @root.name)
            names = @definitions.values.map(&:name)
            return unless original.hierarchy.keys.sort == names.sort
            return if original.hierarchy.values.any? { |mod| mod.operations.any? { |op| op.name.start_with?('llhd.') } }

            Host.project(original.bytecode, names)
          end

          def build(fresh:)
            @modules = {}.compare_by_identity
            @definitions.values.map do |definition|
              component = definition.component
              children = definition.children.transform_values { |child| @modules.fetch(child) }
              args = { top_name: definition.name, parameters: definition.parameters, children: children }
              args[:memory_data] = definition.memory_data if definition.memory_data.any?
              # An image supplied by a live instance supersedes the initial
              # contents of the imported definition.
              mod = unless fresh || definition.memory_data.any?
                      component.cached_imported_circt_module(top_name: definition.name, parameters: definition.parameters)
                    end
              mod ||= component.build_circt_module(**args)
              @modules[definition] = mod = bind_instances(mod, definition)
              behavior = component._behavior_block if component.respond_to?(:_behavior_block)
              external = behavior&.options&.fetch(:external_state, false)
              [mod, component.name.to_s.dup.freeze, external, component.instance_variable_get(:@_rhdl_source_root)]
            end
          end

          private

          def visit(component, name_override = nil, parameters:, memory_data: {}, child_bindings: {})
            binding = component.resolve_codegen_parameters(parameters)
            key = [component, binding, memory_data, child_bindings]
            return @definitions.fetch(key) if @definitions.key?(key)
            raise ArgumentError, "Recursive CIRCT hierarchy at #{component}" if @active[component]

            @active[component] = true
            children = {}
            component._instance_defs.each do |instance|
              name = instance.fetch(:name).to_s
              raise ArgumentError, "Duplicate instance #{component}.#{name}" if children.key?(name)

              args = child_bindings.fetch(instance.fetch(:name)) do
                { parameters: component.resolve_child_parameters(instance, binding) }
              end
              children[name] = visit(instance.fetch(:component_class), **args)
            end
            @active.delete(component)
            name = name_override&.to_s || component.verilog_module_name
            @definitions[key] = Definition.new(component, binding, children, name.dup, memory_data)
          end

          def assign_names
            # Definitions are in postorder. If two parents bind different
            # versions of a child, their symbols must differ as well.
            groups = @definitions.values.group_by(&:name)
            @definitions.each_value do |definition|
              next if definition.equal?(@root) || groups.fetch(definition.name).size == 1

              params = definition.parameters.sort_by { |key, _| key.to_s }
              signature = [definition.component.name, params]
              signature << definition.memory_data if definition.memory_data.any?
              signature << definition.children.transform_values(&:name) if definition.children.any?
              digest = Digest::SHA256.hexdigest(JSON.generate(signature))
              definition.name = "#{definition.name}__#{digest[0, 12]}"
            end
            names = @definitions.values.map(&:name)
            raise ArgumentError, 'Conflicting CIRCT module names' unless names.uniq.length == names.length
          end

          def bind_instances(mod, definition)
            return mod if mod.instances.empty?

            instances = mod.instances.map do |instance|
              child = definition.children[instance.name.to_s]
              # Imported instance names may have been escaped in the Ruby DSL.
              child ||= definition.children.values.find { |item| item.name == instance.module_name.to_s }
              raise ArgumentError, "Unknown instance #{mod.name}.#{instance.name}" unless child

              target = @modules.fetch(child)
              connections = instance.connections.dup
              connected = connections.map { |conn| conn.port_name.to_s }.to_set
              target.ports.each do |port|
                next if port.direction.to_s != 'in' || connected.include?(port.name.to_s)
                # The MLIR instance requires one operand per input. Keep its
                # zero tie-off visible to the runtime and netlist as well.
                value = IR::Literal.new(value: port.default || 0, width: port.width)
                connections << IR::PortConnection.new(port_name: port.name, signal: value, direction: :in)
              end
              IR::Instance.new(name: instance.name, module_name: target.name, connections: connections,
                               parameters: target.parameters)
            end
            mod.with(instances: instances)
          end
        end
        private_constant :Elaboration
      end
    end
  end
end
