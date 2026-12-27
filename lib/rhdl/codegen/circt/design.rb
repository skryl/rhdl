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

        # Public native consumers also accept typed nodes produced by imports
        # and by hand. Verify these once as a complete translation unit before
        # deriving the single module that the native ABI executes.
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

          Verifier.verify!(MLIR.generate(modules))
          root.instances.empty? ? root : Flatten.to_flat_module(modules, top: root.name)
        end

        def self.root_module(modules)
          used = modules.flat_map { |mod| mod.instances.map { |inst| inst.module_name.to_s } }.to_set
          roots = modules.reject { |mod| used.include?(mod.name.to_s) }
          roots.first if roots.size == 1
        end
        private_class_method :root_module

        # Keep the importer's diagnostics available to the CLI even for a
        # partially raised library or a design with declared black boxes.
        # Only a complete hierarchy has an executable projection.
        def self.import_mlir(text, top: nil, strict: true, extern_modules: [])
          source = text.dup.freeze
          result = Import.from_mlir(source, strict: strict, top: top, extern_modules: extern_modules)
          return [result, nil] unless result.success?

          modules = result.modules
          names = modules.map { |mod| mod.name.to_s }.to_set
          unresolved = modules.any? { |mod| mod.instances.any? { |inst| !names.include?(inst.module_name.to_s) } }
          return [result, nil] if unresolved

          root = top.to_s.empty? ? root_module(modules) : modules.find { |mod| mod.name.to_s == top.to_s }
          unless root
            Verifier.verify!(source)
            return [result, nil]
          end

          lines = source.lines
          entries = (modules.reject { |mod| mod.equal?(root) } + [root]).map do |mod|
            span = result.module_spans.fetch(mod.name.to_s)
            [mod, lines[(span[:start_line] - 1)...span[:end_line]].join.strip]
          end
          design = new(entries, lines: lines, spans: result.module_spans) { source }
          if block_given?
            wrapper = yield design
            unless wrapper.is_a?(IR::ModuleOp) && wrapper.instances.any? { |inst| inst.module_name.to_s == root.name.to_s }
              raise ArgumentError, "Wrapper must instantiate imported top #{root.name}"
            end

            # Add a sibling of the imported top inside the original
            # symbol table. Extracting just the hw.module bodies would
            # drop the enclosing attributes and file-level MLIR aliases.
            after_top = result.module_spans.fetch(root.name.to_s).fetch(:end_line)
            design = new(entries + [[wrapper, nil]], lines: lines, spans: result.module_spans) do |body|
              # Preserve span indexes for modules after the wrapper.
              lines[after_top - 1] += "\n#{body}\n"
              lines.join
            end
          end
          [result, design]
        end

        # A caller may build a wrapper around the frozen imported design.
        # Keep the root of the original design as the source of the port
        # types, even if a separately raised class is available.
        def self.from_mlir(text, top: nil, emission: nil, hints: nil, &wrapper)
          unless wrapper
            design = allocate
            design.send(:initialize_verified, text, top, emission, hints)
            return design
          end

          result, design = import_mlir(text, top: top, &wrapper)
          return design if design

          errors = result.diagnostics.map(&:message)
          raise ArgumentError, errors.empty? ? 'Expected a single, fully bound top module in CIRCT package' : errors.join("\n")
        end

        def self.from_instance(component, top_name: nil)
          klass = component.class
          unless klass.respond_to?(:to_circt_design)
            raise ArgumentError, "Unsupported component for CIRCT compilation: #{klass}"
          end

          hierarchy = Elaboration.new(klass, top_name, **Elaboration.capture(component))
          cached_design(hierarchy.build({}, false))
        end

        def self.compile(component, top_name: nil, parameters: {}, core_mlir_path: nil, fresh: false, memory_data: {})
          source = fresh ? {} : component.extract_module_texts_from_mlir(core_mlir_path)
          hierarchy = Elaboration.new(component, top_name, parameters: parameters, memory_data: memory_data)
          entries = hierarchy.build(source, fresh)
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

        def initialize(entries, lines: nil, spans: nil)
          @modules = entries.map(&:first)
          @top = @modules.last
          lookup = MLIR.build_module_lookup(@modules)
          @component_names = entries.to_h { |mod, _text, class_name| [mod.name.to_s, class_name] }.freeze
          @external_state_modules = entries.filter_map do |mod, _, _, external|
            mod.name.to_s if external
          end.freeze
          @source_map = {}
          @source_files = {}
          @provenance = {}.freeze
          bodies = entries.map do |mod, text|
            @source_map[mod.name.to_s] = text ? :source : :generated
            text || MLIR.generate_module(mod, module_lookup: lookup, sources: @source_files)
          end
          @top_mlir = bodies.last.freeze
          @mlir = if block_given?
                    yield(@top_mlir).freeze
                  elsif bodies.length == 1
                    @top_mlir
                  else
                    bodies.join("\n\n").freeze
                  end
          verified = Verifier.compile(@mlir)
          @fingerprint = verified.fingerprint
          @bytecode = verified.bytecode
          @top_name = @top.name.to_s.dup.freeze
          @views = {}
          @view_lock = Mutex.new
          @runtime_mlir = spans ? project_runtime_mlir(lines, spans, lookup) : @mlir
          freeze_graph(@source_files)
          @source_map.freeze
          freeze_graph(@modules)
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
          @top || modules.last
        end

        def modules
          @modules || typed_modules
        end

        def debug_map
          all = hierarchy
          @view_lock.synchronize do
            @views[:debug_map] ||= SourceMap.new(all, top_name, fingerprint, @source_files)
          end
        end

        def typed_modules
          all = hierarchy
          names = @hints ? debug_map.verified_names(@hints) : {}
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
          return @runtime_mlir if @runtime_mlir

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

        def initialize_verified(source, selected, emission, hints)
          verified = Verifier.compile(source)
          @bytecode = verified.bytecode
          @fingerprint = verified.fingerprint
          @mlir = source.b.start_with?("ML\xefR".b) ? Host.project(bytecode) : source.dup.freeze
          @views = {}
          @view_lock = Mutex.new
          @source_files = Array(emission&.files).to_h { |file| [file.to_s, Digest::SHA256.file(file).hexdigest] }
          freeze_graph(@source_files)
          @provenance = emission&.provenance ? JSON.parse(JSON.generate(emission.provenance)) : {}
          freeze_graph(@provenance)
          provided = hints || emission&.hints
          @hints = JSON.parse(JSON.generate(provided)) if provided
          freeze_graph(@hints) if @hints
          all = definitions
          if selected.to_s.empty?
            roots = all.values.reject(&:external?).map(&:name) - all.values.flat_map(&:children)
            unless roots.size == 1
              raise ArgumentError, "Expected a single top module, candidates [#{roots.sort.join(', ')}]"
            end
            selected = roots.first
          end
          @top_name = selected.to_s.dup.freeze
          raise ArgumentError, "Unknown CIRCT top #{@top_name}" unless all.key?(@top_name)
          @top_mlir = @mlir
          @source_map = hierarchy.keys.to_h { |name| [name, :source] }.freeze
          @component_names = {}.freeze
          @external_state_modules = [].freeze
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

        # Native MLIR execution infers the root. Keep the selected hierarchy
        # and file-level declarations, omitting only unrelated module bodies.
        # The full, verified translation unit remains available for export.
        def selected_hierarchy(lines, spans, lookup)
          return @mlir if spans.size == 1

          omitted = spans.keys - Import.reachable_module_names(@top.name, lookup)
          return @mlir if omitted.empty?

          selected = lines.dup
          omitted.each do |name|
            span = spans.fetch(name)
            selected.fill('', (span.fetch(:start_line) - 1)...span.fetch(:end_line))
          end
          selected.join
        end

        def project_runtime_mlir(lines, spans, lookup)
          text = selected_hierarchy(lines, spans, lookup)
          # The native parser cannot read operation locations. CIRCT's
          # standard assembly printer omits them without running any passes.
          if text.include?('loc(') && text.match?(/^[ \t]*[^#\s][^\n]*[ \t]loc\(/)
            text, error, status = Open3.capture3(Verifier.require_tool!('circt-opt'), '--mlir-disable-threading',
                                                 stdin_data: text)
            raise ArgumentError, "CIRCT runtime MLIR projection failed\n#{error}" unless status.success?
          end
          return @mlir if text.equal?(@mlir)

          Verifier.verify!(text)
          text.freeze
        end

        def project_flat(prefix)
          mod = if @modules.nil? && prefix.empty?
                  require_relative 'typed_view'
                  TypedView.lower(self)
                elsif prefix.empty? && top.instances.empty?
                  top
                else
                  Flatten.to_flat_module(modules, top: top.name, prefix: prefix)
                end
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

          def build(source, fresh)
            @modules = {}.compare_by_identity
            @definitions.values.map do |definition|
              component = definition.component
              children = definition.children.transform_values { |child| @modules.fetch(child) }
              args = { top_name: definition.name, parameters: definition.parameters, children: children }
              args[:memory_data] = definition.memory_data if definition.memory_data.any?
              # Imported operations and source text describe the original
              # memory contents. Regenerate any module with a loaded image.
              mod, text = if fresh || definition.memory_data.any?
                            [component.build_circt_module(**args), nil]
                          else
                            component.mlir_hierarchy_entry(source_module_texts: source, **args)
                          end
              @modules[definition] = mod = bind_instances(mod, definition)
              behavior = component._behavior_block if component.respond_to?(:_behavior_block)
              external = behavior&.options&.fetch(:external_state, false)
              [mod, text, component.name.to_s.dup.freeze, external]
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
