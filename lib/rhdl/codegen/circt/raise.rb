# frozen_string_literal: true

require 'fileutils'
require 'set'

module RHDL
  module Codegen
    module CIRCT
      class RaiseResult
        attr_reader :files_written, :diagnostics

        def initialize(files_written:, diagnostics: [])
          @files_written = files_written
          @diagnostics = diagnostics
        end

        def success?
          @diagnostics.none? { |d| d.severity.to_s == 'error' }
        end
      end

      class SourceResult
        attr_reader :sources, :diagnostics, :modules

        def initialize(sources:, diagnostics: [], modules: [])
          @sources = sources
          @diagnostics = diagnostics
          @modules = modules
        end

        def success?
          @diagnostics.none? { |d| d.severity.to_s == 'error' }
        end
      end

      class ComponentResult
        attr_reader :components, :namespace, :diagnostics

        def initialize(components:, namespace:, diagnostics: [])
          @components = components
          @namespace = namespace
          @diagnostics = diagnostics
        end

        def success?
          @diagnostics.none? { |d| d.severity.to_s == 'error' }
        end
      end

      class FormatResult
        attr_reader :diagnostics

        def initialize(diagnostics: [])
          @diagnostics = diagnostics
        end

        def success?
          @diagnostics.none? { |d| d.severity.to_s == 'error' }
        end
      end

      module Raise
        module_function

        MAX_EMITTED_LINE_LENGTH = 100

        # Raise CIRCT nodes/MLIR into in-memory Ruby DSL source strings.
        # Returns {module_name => ruby_source}.
        def to_sources(nodes_or_mlir, top: nil, strict: false)
          modules, diagnostics = resolve_modules_and_diagnostics(nodes_or_mlir, top: top, strict: strict)
          sources = {}

          # Class and identifier conversion is lossy. Detect ambiguity before
          # writing files or loading classes into a caller's namespace.
          conflicts = name_conflicts(modules, 'module', diagnostics) { |name| camelize(name) }
          modules.each do |mod|
            conflicts |= name_conflicts(mod.instances, "#{mod.name} instance", diagnostics) { |name| sanitize_name(name) }
            conflicts |= name_conflicts(mod.ports, "#{mod.name} port", diagnostics) { |name| sanitize_name(name) }
          end
          if conflicts
            return SourceResult.new(sources: {}, diagnostics: diagnostics, modules: modules)
          end

          modules.each do |mod|
            class_name = camelize(mod.name)
            sources[mod.name.to_s] = emit_component(mod, class_name, diagnostics, strict: strict)
          end

          append_missing_top_error(modules, diagnostics, top)
          SourceResult.new(sources: sources, diagnostics: diagnostics, modules: modules)
        end

        def name_conflicts(definitions, scope, diagnostics)
          collisions = definitions.group_by { |item| yield(item.name) }.select { |_name, group| group.length > 1 }
          collisions.each do |target, group|
            names = group.map(&:name).join(', ')
            diagnostics << Diagnostic.new(severity: :error, op: 'raise.name',
                                          message: "#{scope} names #{names} map to the same Ruby name #{target}")
          end
          !collisions.empty?
        end
        private_class_method :name_conflicts

        def to_dsl(nodes_or_mlir, out_dir:, top: nil, strict: false, format: false)
          source_result = to_sources(nodes_or_mlir, top: top, strict: strict)

          FileUtils.mkdir_p(out_dir)
          files_written = []

          source_result.sources.each do |module_name, ruby|
            out_path = File.join(out_dir, "#{underscore(module_name)}.rb")
            File.write(out_path, ruby)
            files_written << out_path
          end

          if format
            format_result = format_output_dir(out_dir)
            source_result.diagnostics.concat(format_result.diagnostics)
          end

          RaiseResult.new(files_written: files_written, diagnostics: source_result.diagnostics.dup)
        end

        def format_output_dir(out_dir)
          diagnostics = []
          format_generated_output_dir(out_dir, diagnostics)
          FormatResult.new(diagnostics: diagnostics)
        end

        # Raise CIRCT nodes/MLIR into loaded Ruby DSL component classes.
        # Returns {module_name => component_class}.
        def to_components(nodes_or_mlir, namespace: Module.new, top: nil, strict: false)
          assembly = nodes_or_mlir.is_a?(String) && !nodes_or_mlir.b.start_with?("ML\xefR".b)
          source_module_texts = assembly ? module_texts_by_name(nodes_or_mlir) : {}
          source_result = to_sources(nodes_or_mlir, top: top, strict: strict)
          diagnostics = source_result.diagnostics.dup
          # Diagnostics can describe a partial source projection. Never load
          # those definitions into a caller's namespace for a strict import.
          if strict && !source_result.success?
            return ComponentResult.new(components: {}, namespace: namespace, diagnostics: diagnostics)
          end

          # Only publish completed components to the caller. A failed strict
          # conversion must not delete or replace existing constants.
          destination = namespace
          namespace = Module.new if strict
          components = {}
          module_by_name = source_result.modules.each_with_object({}) { |mod, memo| memo[mod.name.to_s] = mod }

          pending = source_result.sources.map do |module_name, ruby|
            { module_name: module_name, ruby: ruby, last_error: nil }
          end

          pass_limit = [pending.length + 1, 1].max
          pass = 0
          while pending.any? && pass < pass_limit
            pass += 1
            next_pending = []
            loaded_this_pass = false

            pending.each do |entry|
              module_name = entry[:module_name]
              ruby = entry[:ruby]
              class_name = camelize(module_name)

              begin
                namespace.send(:remove_const, class_name) if namespace.const_defined?(class_name, false)
                namespace.module_eval(ruby, "(circt_raise/#{module_name}.rb)", 1)
                unless namespace.const_defined?(class_name, false)
                  diagnostics << Diagnostic.new(
                    severity: :error,
                    message: "Raised source for #{module_name} did not define #{class_name}",
                    line: nil,
                    column: nil,
                    op: 'raise.components'
                  )
                  next
                end

                component = namespace.const_get(class_name, false)
                # Cache the original MLIR text only when it does not contain
                # LLHD signal/drive patterns.  When LLHD ops are present the
                # MLIR generator must re-emit the module to normalize relay
                # assigns into inlined hw.output expressions; caching the raw
                # text would bypass that normalization.
                mod_text = source_module_texts[module_name]
                cache_text = mod_text && !mod_text.match?(/\bllhd\./)
                attach_imported_circt_module!(
                  component,
                  module_by_name[module_name],
                  module_text: cache_text ? mod_text : nil
                )
                components[module_name] = component
                loaded_this_pass = true
              rescue NameError => e
                next_pending << entry.merge(last_error: e)
              rescue StandardError, ScriptError => e
                diagnostics << Diagnostic.new(
                  severity: :error,
                  message: "Failed loading raised component #{module_name}: #{e.class}: #{e.message}",
                  line: nil,
                  column: nil,
                  op: 'raise.components'
                )
              end
            end

            if next_pending.empty?
              pending = []
              break
            end
            unless loaded_this_pass
              pending = next_pending
              break
            end

            pending = next_pending
          end

          pending.each do |entry|
            e = entry[:last_error]
            msg = if e
                    "Failed loading raised component #{entry[:module_name]} after dependency retries: #{e.class}: #{e.message}"
                  else
                    "Failed loading raised component #{entry[:module_name]} after dependency retries"
                  end
            diagnostics << Diagnostic.new(
              severity: :error,
              message: msg,
              line: nil,
              column: nil,
              op: 'raise.components'
            )
          end

          relink_instance_component_classes!(components)
          components.each_value do |component|
            component.instance_variable_set(:@_circt_import_signature, component.circt_declaration_signature)
          end

          if strict
            if diagnostics.any? { |d| d.severity.to_s == 'error' }
              components.clear
            else
              components.each do |name, klass|
                constant = camelize(name)
                destination.send(:remove_const, constant) if destination.const_defined?(constant, false)
                destination.const_set(constant, klass)
              end
            end
          end
          ComponentResult.new(components: components, namespace: destination, diagnostics: diagnostics)
        end

        def attach_imported_circt_module!(component_class, mod, module_text: nil)
          return unless component_class && mod

          component_class.instance_variable_set(:@_imported_circt_module, mod)
          component_class.instance_variable_set(:@_imported_circt_module_text, module_text&.strip)
          component_class.instance_variable_set(:@_raised_from_imported_circt, true)
        end

        def relink_instance_component_classes!(components)
          return if components.nil? || components.empty?

          components.each_value do |component_class|
            next unless component_class.respond_to?(:_instance_defs)

            component_class._instance_defs.each do |inst_def|
              module_name = inst_def[:module_name].to_s
              replacement = components[module_name]
              next unless replacement

              inst_def[:component_class] = replacement
            end
          end
        end

        # Historical arrow signatures predate the pinned HW dialect. Only a
        # source-generation request for that syntax can use the compatibility
        # reader. A verified module or bytecode is always projected by the host.
        def import_for_raising(input, top:, strict:)
          ImportResult.from_design(Design.from_mlir(input, top: top))
        rescue Design::TopSelectionError => library
          library.report
        rescue ArgumentError => error
          if error.is_a?(InvalidModule) && ImportResult.historical?(input)
            return Import.from_mlir(input, top: top, strict: strict)
          end

          diagnostic = Diagnostic.new(severity: :error, message: error.message, op: 'raise.verify')
          ImportResult.new(modules: [], diagnostics: [diagnostic])
        end

        def resolve_modules_and_diagnostics(input, top: nil, strict: false)
          input = import_for_raising(input, top: top, strict: strict) if input.is_a?(String)
          case input
          when ImportResult
            [input.modules, input.diagnostics.dup]
          when Design
            begin
              [input.typed_modules, []]
            rescue TypedView::Unsupported => e
              [[], [Diagnostic.new(severity: :error, message: e.message, line: nil,
                                   column: nil, op: e.operation || 'raise.typed_view')]]
            end
          when IR::Package
            [input.modules, []]
          when IR::ModuleOp
            [[input], []]
          when Array
            [input, []]
          else
            raise ArgumentError, "Unsupported CIRCT input for raising: #{input.class}"
          end
        end

        def append_missing_top_error(modules, diagnostics, top)
          return unless top
          return if modules.any? { |m| m.name.to_s == top.to_s }

          message = "Top module '#{top}' not found in CIRCT package"
          return if diagnostics.any? { |diagnostic| diagnostic.message == message }

          diagnostics << Diagnostic.new(
            severity: :error,
            message: message,
            line: nil,
            column: nil,
            op: 'raise'
          )
        end

        def emit_component(mod, class_name, diagnostics, strict: false)
          structure_plan = build_structure_plan(mod, diagnostics)
          memory_plan = build_memory_plan(mod, diagnostics)
          combined_structure_plan = {
            lines: structure_plan[:lines],
            bridge_assignments: Array(structure_plan[:bridge_assignments]) + Array(memory_plan[:bridge_assignments]),
            bridge_wires: Array(structure_plan[:bridge_wires]) + Array(memory_plan[:bridge_wires]),
            structural_output_targets: structure_plan[:structural_output_targets]
          }
          dsl_features = dsl_features_for_module(mod, structure_plan: combined_structure_plan)
          base = dsl_features[:sequential] ? 'RHDL::Sim::SequentialComponent' : 'RHDL::Sim::Component'

          lines = []
          lines << '# frozen_string_literal: true'
          lines << ''
          lines << "class #{class_name} < #{base}"
          lines << '  include RHDL::DSL::Behavior' if dsl_features[:behavior]
          lines << '  include RHDL::DSL::Sequential' if dsl_features[:sequential]
          lines << '  include RHDL::DSL::Memory' if dsl_features[:memory]
          lines << '  def self.verilog_module_name'
          lines << "    #{mod.name.to_s.inspect}"
          lines << '  end'
          lines << ''

          emit_module_parameters(lines, mod, diagnostics)

          mod.ports.each do |port|
            width_arg = port.width.to_i == 1 ? '' : ", width: #{port.width.to_i}"
            default_arg = port.direction == :in && !port.default.nil? ? ", default: #{port.default.to_i}" : ''
            lines << "  #{port.direction == :out ? 'output' : 'input'} :#{sanitize_name(port.name)}#{width_arg}#{default_arg}"
          end
          lines << ''

          emit_memory_declarations(lines, memory_plan)

          extra_wires = combined_structure_plan[:bridge_wires]
          inferred_wires = infer_referenced_internal_wires(mod, extra_wires: extra_wires)
          emit_internal_wires(lines, mod, extra_wires: extra_wires + inferred_wires)
          emit_structure(lines, structure_plan)

          if dsl_features[:sequential]
            emit_sequential(lines, mod, diagnostics, strict: strict)
          end

          emit_behavior(
            lines,
            mod,
            diagnostics,
            strict: strict,
            bridge_assignments: combined_structure_plan[:bridge_assignments],
            structural_output_targets: structure_plan[:structural_output_targets],
            behavior_plan: dsl_features[:behavior_plan]
          )

          lines << 'end'
          lines << ''
          lines.join("\n")
        end

        def dsl_features_for_module(mod, structure_plan: nil)
          structure_plan ||= build_structure_plan(mod, [])
          behavior_plan = behavior_plan_for_module(
            mod,
            bridge_assignments: structure_plan[:bridge_assignments],
            structural_output_targets: structure_plan[:structural_output_targets]
          )
          sequential = Array(mod.processes).any?(&:clocked)
          memory = memory_feature_for_module?(mod)

          {
            behavior: sequential || behavior_plan[:emit],
            sequential: sequential,
            memory: memory,
            behavior_plan: behavior_plan
          }
        end

        def behavior_plan_for_module(mod, bridge_assignments:, structural_output_targets:)
          driven_outputs = Set.new(Array(structural_output_targets).map { |name| sanitize_name(name) })
          driven_outputs.merge(sequentially_driven_targets(mod))
          assign_counts = Hash.new(0)
          Array(mod.assigns).each { |assign| assign_counts[sanitize_name(assign.target)] += 1 }

          emitted_assignments = []
          Array(bridge_assignments).each { |assign| emitted_assignments << assign }

          Array(mod.assigns).each do |assign|
            original_target = sanitize_name(assign.target)
            next if redundant_self_assign?(assign, original_target, assign_counts)

            emitted_assignments << assign
            driven_outputs << original_target if output_port?(mod, original_target)
          end

          output_targets = Array(mod.ports).select { |p| p.direction == :out }.map { |p| sanitize_name(p.name) }.to_set
          missing_outputs = (output_targets - driven_outputs).to_a.sort

          {
            assignments: emitted_assignments,
            missing_outputs: missing_outputs,
            emit: emitted_assignments.any? || missing_outputs.any?
          }
        end

        def sequentially_driven_targets(mod)
          Array(mod.processes).each_with_object(Set.new) do |process, driven|
            collect_sequential_assignment_targets(Array(process.statements), driven)
          end
        end

        def collect_sequential_assignment_targets(statements, driven)
          Array(statements).each do |stmt|
            case stmt
            when IR::SeqAssign
              driven << sanitize_name(stmt.target)
            when IR::If
              collect_sequential_assignment_targets(Array(stmt.then_statements), driven)
              collect_sequential_assignment_targets(Array(stmt.else_statements), driven)
            end
          end
        end

        def memory_feature_for_module?(mod)
          return true if Array(mod.memories).any? || Array(mod.write_ports).any? || Array(mod.sync_read_ports).any?
          seen_exprs = Set.new
          Array(mod.assigns).any? { |assign| expr_contains_memory_feature?(assign.expr, seen_exprs: seen_exprs) } ||
            Array(mod.processes).any? { |process| statements_contain_memory_feature?(process.statements, seen_exprs: seen_exprs) }
        end

        def statements_contain_memory_feature?(statements, seen_exprs: Set.new)
          Array(statements).any? do |stmt|
            case stmt
            when IR::SeqAssign
              expr_contains_memory_feature?(stmt.expr, seen_exprs: seen_exprs)
            when IR::If
              expr_contains_memory_feature?(stmt.condition, seen_exprs: seen_exprs) ||
                statements_contain_memory_feature?(stmt.then_statements, seen_exprs: seen_exprs) ||
                statements_contain_memory_feature?(stmt.else_statements, seen_exprs: seen_exprs)
            else
              false
            end
          end
        end

        def expr_contains_memory_feature?(expr, seen_exprs: Set.new)
          return false if expr.nil?

          oid = expr.object_id
          return false if seen_exprs.include?(oid)

          seen_exprs << oid
          return true if expr.is_a?(IR::MemoryRead)

          expr_children(expr).any? { |child| expr_contains_memory_feature?(child, seen_exprs: seen_exprs) }
        end

        def emit_module_parameters(lines, mod, diagnostics)
          params = mod.parameters || {}
          return if params.empty?

          emitted = 0
          params.each do |name, value|
            case value
            when Integer
              lines << "  parameter :#{sanitize_name(name)}, default: #{value}"
              emitted += 1
            when true, false
              lines << "  parameter :#{sanitize_name(name)}, default: #{value}"
              emitted += 1
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unsupported module parameter #{name}=#{value.inspect} (#{value.class}) while raising #{mod.name}",
                line: nil,
                column: nil,
                op: 'raise.module_params'
              )
            end
          end

          lines << '' if emitted.positive?
        end

        def build_memory_plan(mod, _diagnostics)
          memory_by_name = Array(mod.memories).each_with_object({}) { |memory, acc| acc[memory.name.to_s] = memory }
          declaration_lines = Array(mod.memories).map do |memory|
            initial = Array(memory.initial_data)
            image = initial.empty? ? '' : ", initial: #{initial.inspect}"
            "  memory :#{sanitize_name(memory.name)}, depth: #{memory.depth.to_i}, width: #{memory.width.to_i}#{image}"
          end

          bridge_assignments = []
          bridge_wires = []

          Array(mod.write_ports).each_with_index do |write_port, idx|
            memory = memory_by_name[write_port.memory.to_s]
            addr_name = "#{sanitize_name(write_port.memory)}__write_addr_#{idx}"
            data_name = "#{sanitize_name(write_port.memory)}__write_data_#{idx}"
            enable_name = "#{sanitize_name(write_port.memory)}__write_enable_#{idx}"

            bridge_wires << { name: addr_name, width: write_port.addr.width.to_i }
            bridge_wires << { name: data_name, width: write_port.data.width.to_i }
            bridge_wires << { name: enable_name, width: 1 }
            bridge_assignments << IR::Assign.new(target: addr_name, expr: write_port.addr)
            bridge_assignments << IR::Assign.new(target: data_name, expr: write_port.data)
            bridge_assignments << IR::Assign.new(target: enable_name, expr: write_port.enable)

            declaration_lines << format(
              "  sync_write :%s, clock: :%s, enable: :%s, addr: :%s, data: :%s",
              sanitize_name(write_port.memory),
              sanitize_name(write_port.clock),
              sanitize_name(enable_name),
              sanitize_name(addr_name),
              sanitize_name(data_name)
            )

            next unless memory
          end

          Array(mod.sync_read_ports).each_with_index do |read_port, idx|
            addr_name = "#{sanitize_name(read_port.memory)}__read_addr_#{idx}"
            enable_name = "#{sanitize_name(read_port.memory)}__read_enable_#{idx}"
            bridge_wires << { name: addr_name, width: read_port.addr.width.to_i }
            bridge_assignments << IR::Assign.new(target: addr_name, expr: read_port.addr)

            read_line = +"  sync_read :#{sanitize_name(read_port.data)}, from: :#{sanitize_name(read_port.memory)},"
            read_line << " clock: :#{sanitize_name(read_port.clock)}, addr: :#{sanitize_name(addr_name)}"

            if read_port.enable
              bridge_wires << { name: enable_name, width: 1 }
              bridge_assignments << IR::Assign.new(target: enable_name, expr: read_port.enable)
              read_line << ", enable: :#{sanitize_name(enable_name)}"
            end

            declaration_lines << read_line
          end

          {
            lines: declaration_lines,
            bridge_assignments: bridge_assignments,
            bridge_wires: bridge_wires
          }
        end

        def emit_memory_declarations(lines, memory_plan)
          return if Array(memory_plan[:lines]).empty?

          lines.concat(Array(memory_plan[:lines]))
          lines << ''
        end

        def emit_internal_wires(lines, mod, extra_wires: [])
          port_names = mod.ports.map { |p| sanitize_name(p.name) }.to_set
          seen = Set.new
          internal = (Array(mod.nets) + Array(mod.regs)).map { |n| [sanitize_name(n.name), n.width.to_i] }
          internal.concat(Array(extra_wires).map { |wire| [sanitize_name(wire[:name]), wire[:width].to_i] })

          internal.each do |name, width|
            next if port_names.include?(name)
            next if seen.include?(name)

            width_arg = width == 1 ? '' : ", width: #{width}"
            lines << "  wire :#{name}#{width_arg}"
            seen << name
          end
          lines << '' unless seen.empty?
        end

        def infer_referenced_internal_wires(mod, extra_wires: [])
          declared = Set.new
          mod.ports.each { |port| declared << sanitize_name(port.name) }
          mod.nets.each { |net| declared << sanitize_name(net.name) }
          mod.regs.each { |reg| declared << sanitize_name(reg.name) }
          Array(extra_wires).each { |wire| declared << sanitize_name(wire[:name]) }

          referenced = {}
          seen_exprs = Set.new

          mod.assigns.each do |assign|
            target = sanitize_name(assign.target)
            next if declared.include?(target)

            width = if assign.expr.respond_to?(:width)
                      assign.expr.width.to_i
                    else
                      1
                    end
            referenced[target] = [referenced[target].to_i, width].max
          end

          mod.assigns.each { |assign| collect_signals_from_expr(assign.expr, referenced, seen_exprs: seen_exprs) }
          mod.processes.each do |process|
            collect_signals_from_statements(Array(process.statements), referenced, seen_exprs: seen_exprs)
          end

          Array(mod.instances).each do |inst|
            Array(inst.connections).each do |conn|
              collect_signals_from_connection(conn.signal, referenced, seen_exprs: seen_exprs)
            end
          end

          referenced.each_with_object([]) do |(name, width), wires|
            next if declared.include?(name)

            wires << { name: name, width: width.to_i.positive? ? width.to_i : 1 }
          end
        end

        def collect_signals_from_statements(statements, referenced, seen_exprs: Set.new)
          Array(statements).each do |stmt|
            case stmt
            when IR::SeqAssign
              collect_signals_from_expr(stmt.expr, referenced, seen_exprs: seen_exprs)
            when IR::If
              collect_signals_from_expr(stmt.condition, referenced, seen_exprs: seen_exprs)
              collect_signals_from_statements(stmt.then_statements, referenced, seen_exprs: seen_exprs)
              collect_signals_from_statements(stmt.else_statements, referenced, seen_exprs: seen_exprs)
            end
          end
        end

        def collect_signals_from_connection(signal, referenced, seen_exprs: Set.new)
          case signal
          when String, Symbol
            name = sanitize_name(signal)
            referenced[name] = [referenced[name].to_i, 1].max
          when IR::Signal
            name = sanitize_name(signal.name)
            referenced[name] = [referenced[name].to_i, signal.width.to_i].max
          when IR::Expr
            collect_signals_from_expr(signal, referenced, seen_exprs: seen_exprs)
          end
        end

        def collect_signals_from_expr(expr, referenced, seen_exprs: Set.new)
          return if expr.nil?

          expr_id = expr.object_id
          return if seen_exprs.include?(expr_id)

          seen_exprs << expr_id

          case expr
          when IR::Signal
            name = sanitize_name(expr.name)
            referenced[name] = [referenced[name].to_i, expr.width.to_i].max
          when IR::UnaryOp
            collect_signals_from_expr(expr.operand, referenced, seen_exprs: seen_exprs)
          when IR::BinaryOp
            collect_signals_from_expr(expr.left, referenced, seen_exprs: seen_exprs)
            collect_signals_from_expr(expr.right, referenced, seen_exprs: seen_exprs)
          when IR::Mux
            collect_signals_from_expr(expr.condition, referenced, seen_exprs: seen_exprs)
            collect_signals_from_expr(expr.when_true, referenced, seen_exprs: seen_exprs)
            collect_signals_from_expr(expr.when_false, referenced, seen_exprs: seen_exprs)
          when IR::Concat
            Array(expr.parts).each { |part| collect_signals_from_expr(part, referenced, seen_exprs: seen_exprs) }
          when IR::Slice
            collect_signals_from_expr(expr.base, referenced, seen_exprs: seen_exprs)
          when IR::Resize
            collect_signals_from_expr(expr.expr, referenced, seen_exprs: seen_exprs)
          when IR::Case
            collect_signals_from_expr(expr.selector, referenced, seen_exprs: seen_exprs)
            expr.cases.each_value do |value|
              collect_signals_from_expr(value, referenced, seen_exprs: seen_exprs)
            end
            collect_signals_from_expr(expr.default, referenced, seen_exprs: seen_exprs)
          when IR::MemoryRead
            collect_signals_from_expr(expr.addr, referenced, seen_exprs: seen_exprs)
          end
        end

        def expr_children(expr)
          case expr
          when IR::UnaryOp
            [expr.operand]
          when IR::BinaryOp
            [expr.left, expr.right]
          when IR::Mux
            [expr.condition, expr.when_true, expr.when_false]
          when IR::Concat
            Array(expr.parts)
          when IR::Slice
            [expr.base]
          when IR::Resize
            [expr.expr]
          when IR::Case
            [expr.selector, expr.default, *expr.cases.values]
          when IR::MemoryRead
            [expr.addr]
          else
            []
          end.compact
        end

        def shared_expr_parent_counts(root)
          counts = Hash.new(0)
          seen = Set.new
          stack = [root]

          until stack.empty?
            expr = stack.pop
            next if expr.nil?

            children = expr_children(expr)
            children.each { |child| counts[child.object_id] += 1 }

            oid = expr.object_id
            next if seen.include?(oid)

            seen << oid
            children.each { |child| stack << child }
          end

          counts
        end

        def shared_simple_behavior_expr_key(expr)
          return nil unless expr.is_a?(IR::Slice)
          return nil unless expr.base.is_a?(IR::Signal)

          [
            :slice,
            sanitize_name(expr.base.name),
            expr.base.width.to_i,
            expr.range.begin,
            expr.range.end,
            expr.width.to_i
          ]
        end

        def shared_simple_expr_occurrence_counts(roots)
          counts = Hash.new(0)
          stack = Array(roots).compact.dup
          seen = Set.new

          until stack.empty?
            expr = stack.pop
            oid = expr.object_id
            next if seen.include?(oid)

            seen << oid
            if (key = shared_simple_behavior_expr_key(expr))
              counts[key] += 1
            end
            expr_children(expr).each do |child|
              stack << child unless child.nil?
            end
          end

          counts
        end

        def expr_depth_exceeds?(root, max_depth:)
          stack = [[root, 1]]
          seen = Set.new

          until stack.empty?
            expr, depth = stack.pop
            next if expr.nil?
            return true if depth > max_depth

            oid = expr.object_id
            next if seen.include?(oid)

            seen << oid
            expr_children(expr).each do |child|
              stack << [child, depth + 1] unless child.nil?
            end
          end

          false
        end

        def hoist_shared_behavior_expr(expr, prefix:, shared_simple_counts: nil, shared_simple_hoisted: nil,
                                       shared_simple_locals: nil, shared_simple_prefix: nil)
          counts = shared_expr_parent_counts(expr)
          hoisted = {}
          locals = []
          rewritten = rewrite_expr_with_behavior_locals(
            expr,
            counts: counts,
            hoisted: hoisted,
            locals: locals,
            prefix: sanitize_name(prefix),
            shared_simple_counts: shared_simple_counts,
            shared_simple_hoisted: shared_simple_hoisted,
            shared_simple_locals: shared_simple_locals,
            shared_simple_prefix: shared_simple_prefix
          )
          [rewritten, locals]
        end

        def rewrite_expr_with_behavior_locals(expr, counts:, hoisted:, locals:, prefix:, shared_simple_counts: nil,
                                              shared_simple_hoisted: nil, shared_simple_locals: nil, shared_simple_prefix: nil)
          return expr if expr.nil? || expr.is_a?(IR::Literal) || expr.is_a?(IR::Signal)

          shared_key = shared_simple_behavior_expr_key(expr)
          if shared_key && shared_simple_counts && shared_simple_counts[shared_key].to_i > 1
            if shared_simple_hoisted&.key?(shared_key)
              return IR::Signal.new(name: shared_simple_hoisted.fetch(shared_key), width: expr.width.to_i)
            end
          end

          oid = expr.object_id
          if hoisted.key?(oid)
            return IR::Signal.new(name: hoisted.fetch(oid), width: expr.width.to_i)
          end

          rewritten_children = expr_children(expr).map do |child|
            rewrite_expr_with_behavior_locals(
              child,
              counts: counts,
              hoisted: hoisted,
              locals: locals,
              prefix: prefix,
              shared_simple_counts: shared_simple_counts,
              shared_simple_hoisted: shared_simple_hoisted,
              shared_simple_locals: shared_simple_locals,
              shared_simple_prefix: shared_simple_prefix
            )
          end
          rewritten = rebuild_expr_with_children(expr, rewritten_children)

          if shared_key && shared_simple_counts && shared_simple_counts[shared_key].to_i > 1
            name = sanitize_name("#{shared_simple_prefix}_local_#{shared_simple_locals.length}")
            shared_simple_locals << { name: name, expr: rewritten, width: rewritten.width.to_i }
            shared_simple_hoisted[shared_key] = name
            return IR::Signal.new(name: name, width: rewritten.width.to_i)
          end

          if hoistable_behavior_expr?(expr, counts)
            name = sanitize_name("#{prefix}_local_#{locals.length}")
            locals << { name: name, expr: rewritten, width: rewritten.width.to_i }
            hoisted[oid] = name
            IR::Signal.new(name: name, width: rewritten.width.to_i)
          else
            rewritten
          end
        end

        def hoistable_behavior_expr?(expr, counts)
          counts[expr.object_id].to_i > 1 &&
            !expr.is_a?(IR::Literal) &&
            !expr.is_a?(IR::Signal)
        end

        def rebuild_expr_with_children(expr, children)
          case expr
          when IR::UnaryOp
            IR::UnaryOp.new(op: expr.op, operand: children.fetch(0), width: expr.width.to_i)
          when IR::BinaryOp
            IR::BinaryOp.new(
              op: expr.op,
              left: children.fetch(0),
              right: children.fetch(1),
              width: expr.width.to_i
            )
          when IR::Mux
            IR::Mux.new(
              condition: children.fetch(0),
              when_true: children.fetch(1),
              when_false: children.fetch(2),
              width: expr.width.to_i
            )
          when IR::Concat
            IR::Concat.new(parts: children, width: expr.width.to_i)
          when IR::Slice
            IR::Slice.new(base: children.fetch(0), range: expr.range, width: expr.width.to_i)
          when IR::Resize
            IR::Resize.new(expr: children.fetch(0), width: expr.width.to_i)
          when IR::Case
            case_values = expr.cases.keys.zip(children.drop(2)).to_h
            IR::Case.new(
              selector: children.fetch(0),
              cases: case_values,
              default: children.fetch(1),
              width: expr.width.to_i
            )
          when IR::MemoryRead
            IR::MemoryRead.new(memory: expr.memory, addr: children.fetch(0), width: expr.width.to_i)
          else
            expr
          end
        end

        def emit_structure(lines, structure_plan)
          return if structure_plan[:lines].empty?

          lines.concat(structure_plan[:lines])
          lines << ''
        end

        def build_structure_plan(mod, diagnostics)
          structure_lines = []
          bridge_assignments = []
          bridge_wires = []
          bridge_wire_names = Set.new
          structural_output_targets = Set.new

          Array(mod.instances).each do |inst|
            params = format_instance_params(inst.parameters || {})
            structure_lines << "  instance :#{sanitize_name(inst.name)}, #{camelize(inst.module_name)}#{params}"
          end

          Array(mod.instances).each do |inst|
            inst_name = sanitize_name(inst.name)
            Array(inst.connections).each do |conn|
              port_name = sanitize_name(conn.port_name)
              signal = conn.signal
              case conn.direction.to_s
              when 'out'
                dest = connection_ref(signal)
                if dest
                  structure_lines << "  port [:#{inst_name}, :#{port_name}] => #{dest}"
                  target_name = signal_name_for_connection(signal)
                  if target_name && output_port?(mod, target_name)
                    structural_output_targets << sanitize_name(target_name)
                  end
                else
                  diagnostics << Diagnostic.new(
                    severity: :warning,
                    message: "Unsupported instance output connection for #{inst.name}.#{conn.port_name}",
                    line: nil,
                    column: nil,
                    op: 'raise.structure'
                  )
                end
              else
                src = connection_ref(signal)
                if src
                  structure_lines << "  port #{src} => [:#{inst_name}, :#{port_name}]"
                elsif signal.is_a?(IR::Expr)
                  bridge_name = "#{inst_name}__#{port_name}__bridge"
                  unless bridge_wire_names.include?(bridge_name)
                    bridge_wire_names << bridge_name
                    bridge_wires << { name: bridge_name, width: signal.width.to_i }
                    bridge_assignments << IR::Assign.new(target: bridge_name, expr: signal)
                  end
                  structure_lines << "  port :#{sanitize_name(bridge_name)} => [:#{inst_name}, :#{port_name}]"
                else
                  diagnostics << Diagnostic.new(
                    severity: :warning,
                    message: "Unsupported instance input connection for #{inst.name}.#{conn.port_name}",
                    line: nil,
                    column: nil,
                    op: 'raise.structure'
                  )
                end
              end
            end
          end

          {
            lines: structure_lines,
            bridge_assignments: bridge_assignments,
            bridge_wires: bridge_wires,
            structural_output_targets: structural_output_targets.to_a
          }
        end

        def format_instance_params(parameters)
          return '' if parameters.nil? || parameters.empty?

          parts = parameters.map do |k, v|
            next unless v.is_a?(Integer) || v.is_a?(Float) || v == true || v == false
            "#{sanitize_name(k)}: #{v.inspect}"
          end.compact
          return '' if parts.empty?

          ", #{parts.join(', ')}"
        end

        def connection_ref(signal)
          case signal
          when String, Symbol
            ":#{sanitize_name(signal)}"
          when IR::Signal
            ":#{sanitize_name(signal.name)}"
          else
            nil
          end
        end

        def signal_name_for_connection(signal)
          case signal
          when String, Symbol
            signal.to_s
          when IR::Signal
            signal.name.to_s
          else
            nil
          end
        end

        def emit_sequential(lines, mod, diagnostics, strict: false)
          registers = Array(mod.regs).to_h { |reg| [sanitize_name(reg.name), reg] }
          mod.processes.each_with_index do |process, process_idx|
            next unless process.clocked

            seq_state = {}
            target_order = []
            lower_seq_statements_to_mux(
              Array(process.statements),
              seq_state: seq_state,
              target_order: target_order,
              mod: mod,
              diagnostics: diagnostics,
              strict: strict,
              mod_name: mod.name
            )
            next if target_order.empty?

            reset_values = process_reset_values_for(process, registers, target_order)
            lines << sequential_header_for_process(process, registers, target_order, reset_values: reset_values)

            seq_assignments = target_order.filter_map do |target|
              expr = seq_state[target.to_s]
              next if expr.nil?

              {
                target: signal_ref(target),
                local_prefix: "#{sanitize_name(target)}_seq_#{process_idx}",
                expr: normalize_sequential_expr(
                  expr,
                  process: process,
                  target: target,
                  reset_value: reset_values[target.to_s]
                )
              }
            end

            unless seq_assignments.empty?
              emit_behavior_assignment_group(
                lines,
                assignments: seq_assignments,
                diagnostics: diagnostics,
                strict: strict,
                indent: 4,
                shared_local_prefix: "#{sanitize_name(mod.name)}_seq_#{process_idx}_shared"
              )
            end

            lines << '  end'
            lines << ''
          end
        end

        def sequential_header_for_process(process, registers, target_order, reset_values:)
          header = "  sequential clock: :#{sanitize_name(process.clock || :clk)}"
          if process.reset
            values = reset_values.empty? ? default_reset_values_for_targets(target_order) : reset_values
            reset = sanitize_name(process.reset)
            header << ", reset: :#{reset}"
            header << ", reset_kind: :sync" if process.reset_kind == :sync
            if process.reset_active_low != RHDL::DSL::Sequential.active_low_reset_name?(reset)
              header << ", reset_active_low: #{!!process.reset_active_low}"
            end
            header << ", reset_values: #{format_register_values(values)}"
          end
          presets = target_order.each_with_object({}) do |target, values|
            key = sanitize_name(target)
            value = registers[key]&.initial_value
            values[key] = value unless value.nil?
          end
          header << ", initial_values: #{format_register_values(presets)}" unless presets.empty?
          "#{header} do"
        end

        def format_register_values(values)
          formatted = values.sort.map { |name, value| "#{sanitize_name(name)}: #{value.inspect}" }.join(', ')
          "{ #{formatted} }"
        end

        def process_reset_values_for(process, registers, target_order)
          values = {}
          Array(process.reset_values).each do |name, value|
            values[sanitize_name(name)] = value
          end

          Array(target_order).each do |target|
            key = sanitize_name(target)
            next if values.key?(key)

            reg = registers[key]
            values[key] = reg.reset_value unless reg.nil? || reg.reset_value.nil?
          end

          return values unless process.reset && values.empty?

          default_reset_values_for_targets(target_order)
        end

        def default_reset_values_for_targets(target_order)
          Array(target_order).each_with_object({}) do |target, acc|
            acc[sanitize_name(target)] = 0
          end
        end

        def normalize_sequential_expr(expr, process:, target:, reset_value:)
          normalized = strip_self_hold_sequential_expr(expr, target: target, clock_name: process.clock)
          normalized = strip_clock_guard_from_seq_expr(
            normalized,
            clock_name: process.clock,
            reset_value: reset_value
          )
          strip_reset_from_seq_expr(
            normalized,
            reset_name: process.reset,
            active_low: process.reset_active_low,
            reset_value: reset_value
          )
        end

        def strip_self_hold_sequential_expr(expr, target:, clock_name:)
          return expr unless expr.is_a?(IR::Mux)
          return expr unless sequential_guard_matches_clock?(expr.condition, clock_name)

          if signal_matches_name?(expr.when_false, target)
            strip_self_hold_sequential_expr(expr.when_true, target: target, clock_name: clock_name)
          else
            expr
          end
        end

        def strip_clock_guard_from_seq_expr(expr, clock_name:, reset_value:)
          return expr unless expr.is_a?(IR::Mux)
          return expr unless literal_matches_value?(expr.when_false, reset_value || 0)
          return expr unless sequential_guard_matches_clock?(expr.condition, clock_name)

          strip_clock_guard_from_seq_expr(expr.when_true, clock_name: clock_name, reset_value: reset_value)
        end

        def strip_reset_from_seq_expr(expr, reset_name:, active_low:, reset_value:)
          return expr if reset_name.nil?

          if expr.is_a?(IR::Mux)
            return expr.without_reset_guard(reset_name: reset_name, active_low: active_low, reset_value: reset_value)
          end

          if active_low && expr.is_a?(IR::BinaryOp) && expr.op == :&
            return expr.right if signal_matches_name?(expr.left, reset_name)
            return expr.left if signal_matches_name?(expr.right, reset_name)
          end

          expr
        end

        def sequential_guard_matches_clock?(expr, clock_name)
          return false if clock_name.nil?

          expr = unwrap_boolean_guard(expr)

          case expr
          when IR::Signal
            signal_matches_name?(expr, clock_name)
          when IR::BinaryOp
            case expr.op
            when :&
              (literal_one?(expr.left) && sequential_guard_matches_clock?(expr.right, clock_name)) ||
                (literal_one?(expr.right) && sequential_guard_matches_clock?(expr.left, clock_name))
            when :|
              (sequential_guard_matches_clock?(expr.left, clock_name) || literal_zero_tree?(expr.left)) &&
                (sequential_guard_matches_clock?(expr.right, clock_name) || literal_zero_tree?(expr.right)) &&
                (sequential_guard_matches_clock?(expr.left, clock_name) || sequential_guard_matches_clock?(expr.right, clock_name))
            else
              false
            end
          else
            false
          end
        end

        def unwrap_boolean_guard(expr)
          return expr unless expr.is_a?(IR::Mux)
          return expr unless literal_one?(expr.when_true) && literal_matches_value?(expr.when_false, 0)

          expr.condition
        end

        def signal_matches_name?(expr, name)
          expr.is_a?(IR::Signal) && sanitize_name(expr.name) == sanitize_name(name)
        end

        def literal_matches_value?(expr, value)
          expr.is_a?(IR::Literal) && expr.value.to_i == value.to_i
        end

        def literal_one?(expr)
          literal_matches_value?(expr, 1)
        end

        def literal_zero_tree?(expr)
          case expr
          when IR::Literal
            expr.value.to_i == 0
          when IR::BinaryOp
            case expr.op
            when :&
              literal_zero_tree?(expr.left) || literal_zero_tree?(expr.right)
            when :|
              literal_zero_tree?(expr.left) && literal_zero_tree?(expr.right)
            else
              false
            end
          else
            false
          end
        end

        def lower_seq_statements_to_mux(statements, seq_state:, target_order:, mod:, diagnostics:, strict:, mod_name:)
          touched = Set.new

          Array(statements).each do |stmt|
            case stmt
            when IR::SeqAssign
              target = sanitize_name(stmt.target)
              seq_state[target] = stmt.expr
              target_order << target unless target_order.include?(target)
              touched << target
            when IR::If
              condition = stmt.condition
              if condition.nil?
                diagnostics << Diagnostic.new(
                  severity: strict ? :error : :warning,
                  message: "Unsupported sequential if condition in #{mod_name}",
                  line: nil,
                  column: nil,
                  op: 'raise.sequential'
                )
                next
              end

              then_state = seq_state.dup
              else_state = seq_state.dup

              then_touched = lower_seq_statements_to_mux(
                Array(stmt.then_statements),
                seq_state: then_state,
                target_order: target_order,
                mod: mod,
                diagnostics: diagnostics,
                strict: strict,
                mod_name: mod_name
              )
              else_touched = lower_seq_statements_to_mux(
                Array(stmt.else_statements),
                seq_state: else_state,
                target_order: target_order,
                mod: mod,
                diagnostics: diagnostics,
                strict: strict,
                mod_name: mod_name
              )

              branch_targets = (then_touched + else_touched).uniq
              branch_targets.each do |target|
                width = seq_target_width(mod, target, then_state[target], else_state[target], seq_state[target])
                prior = seq_state[target] || IR::Signal.new(name: target, width: width)
                when_true = ensure_expr_width(then_state[target] || prior, width)
                when_false = ensure_expr_width(else_state[target] || prior, width)

                seq_state[target] = IR::Mux.new(
                  condition: condition,
                  when_true: when_true,
                  when_false: when_false,
                  width: width
                )
                target_order << target unless target_order.include?(target)
                touched << target
              end
            else
              diagnostics << Diagnostic.new(
                severity: strict ? :error : :warning,
                message: "Unsupported sequential statement #{stmt.class} in #{mod_name}",
                line: nil,
                column: nil,
                op: 'raise.sequential'
              )
            end
          end

          touched.to_a
        end

        def seq_target_width(mod, target, *exprs)
          widths = Array(exprs).compact.map { |expr| expr.respond_to?(:width) ? expr.width.to_i : 0 }

          port = mod.ports.find { |p| sanitize_name(p.name) == target.to_s }
          widths << port.width.to_i if port

          reg = mod.regs.find { |r| sanitize_name(r.name) == target.to_s }
          widths << reg.width.to_i if reg

          net = mod.nets.find { |n| sanitize_name(n.name) == target.to_s }
          widths << net.width.to_i if net

          [widths.max.to_i, 1].max
        end

        def ensure_expr_width(expr, width)
          return IR::Literal.new(value: 0, width: width) if expr.nil?
          return expr if !expr.respond_to?(:width) || expr.width.to_i == width

          IR::Resize.new(expr: expr, width: width)
        end

        def emit_seq_statements(lines, statements, diagnostics:, strict:, indent:, mod_name:)
          Array(statements).each do |stmt|
            case stmt
            when IR::SeqAssign
              emit_assignment(
                lines,
                target: signal_ref(stmt.target),
                expr: stmt.expr,
                diagnostics: diagnostics,
                strict: strict,
                indent: indent
              )
            when IR::If
              condition = expr_to_ruby(stmt.condition, diagnostics, strict: strict)
              if condition.nil?
                diagnostics << Diagnostic.new(
                  severity: :warning,
                  message: "Unsupported sequential if condition in #{mod_name}",
                  line: nil,
                  column: nil,
                  op: 'raise.sequential'
                )
                next
              end

              lines << "#{' ' * indent}if #{condition}"
              emit_seq_statements(
                lines,
                Array(stmt.then_statements),
                diagnostics: diagnostics,
                strict: strict,
                indent: indent + 2,
                mod_name: mod_name
              )
              unless Array(stmt.else_statements).empty?
                lines << "#{' ' * indent}else"
                emit_seq_statements(
                  lines,
                  Array(stmt.else_statements),
                  diagnostics: diagnostics,
                  strict: strict,
                  indent: indent + 2,
                  mod_name: mod_name
                )
              end
              lines << "#{' ' * indent}end"
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unsupported sequential statement #{stmt.class} in #{mod_name}",
                line: nil,
                column: nil,
                op: 'raise.sequential'
              )
            end
          end
        end

        def emit_behavior(lines, mod, diagnostics, strict: false, bridge_assignments: [], structural_output_targets: [], behavior_plan: nil)
          behavior_plan ||= behavior_plan_for_module(
            mod,
            bridge_assignments: bridge_assignments,
            structural_output_targets: structural_output_targets
          )
          return unless behavior_plan[:emit]

          lines << '  behavior do'
          behavior_assignments = []

          assign_counts = Hash.new(0)
          Array(mod.assigns).each { |assign| assign_counts[sanitize_name(assign.target)] += 1 }

          Array(bridge_assignments).each_with_index do |assign, idx|
            target = sanitize_name(assign.target)
            behavior_assignments << {
              target: signal_ref(target),
              expr: assign.expr,
              local_prefix: "#{target}_bridge_#{idx}"
            }
          end

          bridge_count = Array(bridge_assignments).length
          Array(mod.assigns).each_with_index do |assign, idx|
            original_target = sanitize_name(assign.target)
            next if redundant_self_assign?(assign, original_target, assign_counts)

            behavior_assignments << {
              target: signal_ref(original_target),
              expr: assign.expr,
              local_prefix: "#{original_target}_expr_#{idx + bridge_count}"
            }
          end

          unless behavior_assignments.empty?
            emit_behavior_assignment_group(
              lines,
              assignments: behavior_assignments,
              diagnostics: diagnostics,
              strict: strict,
              indent: 4,
              shared_local_prefix: "#{sanitize_name(mod.name)}_behavior_shared"
            )
          end

          missing_outputs = Array(behavior_plan[:missing_outputs])
          unless missing_outputs.empty?
            if strict
              diagnostics << Diagnostic.new(
                severity: :error,
                message: "No direct output assignments were recovered for #{mod.name}; missing outputs: #{missing_outputs.to_a.sort.join(', ')}",
                line: nil,
                column: nil,
                op: 'raise.behavior'
              )
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "No direct output assignments were recovered for #{mod.name}; emitted placeholders for: #{missing_outputs.to_a.sort.join(', ')}",
                line: nil,
                column: nil,
                op: 'raise.behavior'
              )

              missing_outputs.each do |name|
                lines << "    #{signal_ref(name)} <= 0"
              end
            end
          end

          lines << '  end'
        end

        def emit_behavior_assignment_group(lines, assignments:, diagnostics:, strict:, indent:, shared_local_prefix:)
          shared_simple_counts = shared_simple_expr_occurrence_counts(
            Array(assignments).map { |assignment| assignment[:expr] }
          )
          shared_simple_hoisted = {}
          shared_simple_locals = []
          rewritten_assignments = Array(assignments).map do |assignment|
            if expr_depth_exceeds?(assignment[:expr], max_depth: 2048)
              rewritten_expr = assignment[:expr]
              locals = []
            else
              rewritten_expr, locals = hoist_shared_behavior_expr(
                assignment[:expr],
                prefix: assignment[:local_prefix],
                shared_simple_counts: shared_simple_counts,
                shared_simple_hoisted: shared_simple_hoisted,
                shared_simple_locals: shared_simple_locals,
                shared_simple_prefix: shared_local_prefix
              )
            end

            {
              target: assignment[:target],
              expr: rewritten_expr,
              locals: locals
            }
          end

          Array(shared_simple_locals).each do |local|
            emit_local_binding(
              lines,
              name: local[:name],
              expr: local[:expr],
              width: local[:width],
              diagnostics: diagnostics,
              strict: strict,
              indent: indent
            )
          end

          Array(rewritten_assignments).each do |assignment|
            Array(assignment[:locals]).each do |local|
              emit_local_binding(
                lines,
                name: local[:name],
                expr: local[:expr],
                width: local[:width],
                diagnostics: diagnostics,
                strict: strict,
                indent: indent
              )
            end

            emit_assignment(
              lines,
              target: assignment[:target],
              expr: assignment[:expr],
              diagnostics: diagnostics,
              strict: strict,
              indent: indent
            )
          end
        end

        def emit_assignment(lines, target:, expr:, diagnostics:, strict:, indent:)
          cache = {}
          expr_text = expr_to_ruby_cached(expr, diagnostics, strict: strict, cache: cache)
          return if expr_text.nil? || expr_text.empty?

          prefix = ' ' * indent
          inline = "#{target} <= #{expr_text}"
          if prefix.length + inline.length <= MAX_EMITTED_LINE_LENGTH
            lines << "#{prefix}#{inline}"
            return
          end

          lines << "#{prefix}#{target} <="
          lines.concat(
            render_expr_lines(
              expr,
              diagnostics,
              strict: strict,
              indent: indent + 2,
              cache: cache
            )
          )
        end

        def emit_local_binding(lines, name:, expr:, width:, diagnostics:, strict:, indent:)
          cache = {}
          expr_text = expr_to_ruby_cached(expr, diagnostics, strict: strict, cache: cache)
          return if expr_text.nil? || expr_text.empty?

          prefix = ' ' * indent
          # References emitted as self.send(:name) already look up the DSL
          # local. An uppercase assignment would create a Ruby constant and
          # retain a proxy from the current elaboration on the component.
          binding = signal_ref(name) == name ? "#{name} = local" : 'local'
          inline = "#{binding}(:#{name}, #{expr_text}, width: #{width.to_i})"
          if prefix.length + inline.length <= MAX_EMITTED_LINE_LENGTH
            lines << "#{prefix}#{inline}"
            return
          end

          expr_lines = render_expr_lines(
            expr,
            diagnostics,
            strict: strict,
            indent: indent + 2,
            cache: cache
          )
          append_suffix_to_last_line(expr_lines, ',')

          lines << "#{prefix}#{binding}("
          lines << "#{prefix}  :#{name},"
          lines.concat(expr_lines)
          lines << "#{prefix}  width: #{width.to_i}"
          lines << "#{prefix})"
        end

        def render_expr_lines(expr, diagnostics, strict:, indent:, cache:)
          inline = expr_to_ruby_cached(expr, diagnostics, strict: strict, cache: cache)
          return [] if inline.nil? || inline.empty?

          if indent + inline.length <= MAX_EMITTED_LINE_LENGTH || !pretty_breakable_expr?(expr) || expr.is_a?(IR::Mux)
            return ["#{' ' * indent}#{inline}"]
          end

          case expr
          when IR::BinaryOp
            left_lines = render_expr_lines(expr.left, diagnostics, strict: strict, indent: indent + 2, cache: cache)
            right_lines = render_expr_lines(expr.right, diagnostics, strict: strict, indent: indent + 2, cache: cache)
            append_suffix_to_last_line(left_lines, " #{expr.op}")

            lines = ["#{' ' * indent}("]
            lines.concat(left_lines)
            lines.concat(right_lines)
            lines << "#{' ' * indent})#{binary_width_suffix(expr)}"
            lines
          when IR::Mux
            condition_lines = render_expr_lines(
              expr.condition,
              diagnostics,
              strict: strict,
              indent: indent + 2,
              cache: cache
            )
            true_lines = render_expr_lines(
              expr.when_true,
              diagnostics,
              strict: strict,
              indent: indent + 2,
              cache: cache
            )
            false_lines = render_expr_lines(
              expr.when_false,
              diagnostics,
              strict: strict,
              indent: indent + 2,
              cache: cache
            )
            append_suffix_to_last_line(condition_lines, ',')
            append_suffix_to_last_line(true_lines, ',')

            lines = ["#{' ' * indent}mux("]
            lines.concat(condition_lines)
            lines.concat(true_lines)
            lines.concat(false_lines)
            lines << "#{' ' * indent})"
            lines
          when IR::Concat
            lines = ["#{' ' * indent}cat("]
            parts = expr.parts || []
            parts.each_with_index do |part, idx|
              part_lines = render_expr_lines(part, diagnostics, strict: strict, indent: indent + 2, cache: cache)
              if idx < parts.length - 1 && !part_lines.empty?
                part_lines[-1] = "#{part_lines[-1]},"
              end
              lines.concat(part_lines)
            end
            lines << "#{' ' * indent})"
            lines
          else
            ["#{' ' * indent}#{inline}"]
          end
        end

        def expr_to_ruby_cached(expr, diagnostics, strict:, cache:)
          return nil if expr.nil?

          key = [expr.object_id, strict]
          return cache[key] if cache.key?(key)

          cache[key] = expr_to_ruby(expr, diagnostics, strict: strict, cache: cache)
        end

        def pretty_breakable_expr?(expr)
          return false if expr.is_a?(IR::BinaryOp) && (expr.signed? || comparison_op_conflicts_with_assignment?(expr.op))

          expr.is_a?(IR::BinaryOp) || expr.is_a?(IR::Mux) || expr.is_a?(IR::Concat)
        end

        def append_suffix_to_last_line(lines, suffix)
          return lines if lines.empty?

          lines[-1] = "#{lines[-1]}#{suffix}"
          lines
        end

        def redundant_self_assign?(assign, target, assign_counts)
          return false unless assign_counts[target].to_i > 1
          return false unless assign.expr.is_a?(IR::Signal)

          sanitize_name(assign.expr.name) == target
        end

        def input_port?(mod, name)
          mod.ports.any? { |p| p.direction == :in && sanitize_name(p.name) == name.to_s }
        end

        def output_port?(mod, name)
          mod.ports.any? { |p| p.direction == :out && sanitize_name(p.name) == name.to_s }
        end

        def comparison_op_conflicts_with_assignment?(op)
          %i[<= >=].include?(op.to_sym)
        rescue StandardError
          false
        end

        # CIRCT wraps each operation before its result is consumed. The DSL
        # widens sums and products, and simulation can retain negative
        # differences or high bits from a left shift until assignment.
        def binary_width_suffix(expr)
          return '' unless %i[+ - * <<].include?(expr.op.to_sym)

          "[#{expr.width.to_i - 1}..0]"
        end

        def expr_to_ruby(expr, diagnostics, strict: false, cache: nil)
          cache ||= {}

          case expr
          when IR::Literal
            "lit(#{expr.value.inspect}, width: #{expr.width.to_i})"
          when IR::Signal
            signal_ref(expr.name)
          when IR::BinaryOp
            left = expr_to_ruby_cached(expr.left, diagnostics, strict: strict, cache: cache)
            right = expr_to_ruby_cached(expr.right, diagnostics, strict: strict, cache: cache)
            return nil if left.nil? || right.nil?

            if expr.signed?
              method = RHDL::DSL::Signed::METHODS.key(expr.op.to_sym)
              "(#{left}).#{method}(#{right})"
            elsif comparison_op_conflicts_with_assignment?(expr.op)
              method = expr.op.to_sym == :<= ? :ule : :uge
              "(#{left}).#{method}(#{right})"
            else
              "(#{left} #{expr.op} #{right})#{binary_width_suffix(expr)}"
            end
          when IR::UnaryOp
            operand = expr_to_ruby_cached(expr.operand, diagnostics, strict: strict, cache: cache)
            return nil if operand.nil?

            case expr.op.to_s
            when 'reduce_and', 'reduce_or', 'reduce_xor' then "#{expr.op}(#{operand})"
            when '^' then "reduce_xor(#{operand})"
            else "(#{expr.op}#{operand})"
            end
          when IR::Mux
            expr_to_ruby_mux(expr, diagnostics, strict: strict, cache: cache)
          when IR::Slice
            range = expr.range
            if range.begin == range.end
              base = expr_to_ruby_cached(expr.base, diagnostics, strict: strict, cache: cache)
              return nil if base.nil?

              "#{base}[#{range.begin}]"
            else
              base = expr_to_ruby_cached(expr.base, diagnostics, strict: strict, cache: cache)
              return nil if base.nil?

              "#{base}[#{range.end}..#{range.begin}]"
            end
          when IR::Concat
            parts = expr.parts.map { |p| expr_to_ruby_cached(p, diagnostics, strict: strict, cache: cache) }
            return nil if parts.any?(&:nil?)

            "cat(#{parts.join(', ')})"
          when IR::Resize
            value = expr_to_ruby_cached(expr.expr, diagnostics, strict: strict, cache: cache)
            return nil if value.nil?

            padding = expr.width.to_i - expr.expr.width.to_i
            return "cat(lit(0, width: #{padding}), #{value})" if padding.positive?
            return "#{value}[#{expr.width.to_i - 1}..0]" if padding.negative?

            value
          when IR::Case
            selector = expr_to_ruby_cached(expr.selector, diagnostics, strict: strict, cache: cache)
            return nil if selector.nil?

            default_expr =
              if expr.default
                expr_to_ruby_cached(expr.default, diagnostics, strict: strict, cache: cache)
              else
                "lit(0, width: #{expr.width.to_i})"
              end
            return nil if default_expr.nil?

            case_entries = expr.cases.map do |keys, value|
              value_ruby = expr_to_ruby_cached(value, diagnostics, strict: strict, cache: cache)
              return nil if value_ruby.nil?

              ruby_keys = Array(keys).map { |key| ruby_case_key_literal(key) }
              key_ruby = ruby_keys.length == 1 ? ruby_keys.first : "[#{ruby_keys.join(', ')}]"
              "#{key_ruby} => #{value_ruby}"
            end

            "case_expr(#{selector}, { #{case_entries.join(', ')} }, default: #{default_expr}, width: #{expr.width.to_i})"
          when IR::MemoryRead
            addr = expr_to_ruby_cached(expr.addr, diagnostics, strict: strict, cache: cache)
            return nil if addr.nil?

            "mem_read_expr(:#{sanitize_name(expr.memory)}, #{addr}, width: #{expr.width.to_i})"
          else
            if strict
              diagnostics << Diagnostic.new(
                severity: :error,
                message: "Unsupported expression type #{expr.class}; no placeholder emission allowed",
                line: nil,
                column: nil,
                op: 'raise.expr'
              )
              nil
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unsupported expression type #{expr.class}; using 0",
                line: nil,
                column: nil,
                op: 'raise.expr'
              )
              '0'
            end
          end
        end

        def ruby_case_key_literal(key)
          value = key.is_a?(IR::Literal) ? key.value.to_i : key.to_i
          value.inspect
        end

        def expr_to_ruby_mux(expr, diagnostics, strict:, cache:)
          chain = []
          seen = Set.new
          current = expr

          while current.is_a?(IR::Mux)
            key = current.object_id
            if seen.include?(key)
              diagnostics << Diagnostic.new(
                severity: strict ? :error : :warning,
                message: 'Detected cyclic mux chain while raising expression',
                line: nil,
                column: nil,
                op: 'raise.expr'
              )
              return nil if strict
              return '0'
            end

            seen << key
            chain << [current.condition, current.when_true]
            current = current.when_false
          end

          tail = expr_to_ruby_cached(current, diagnostics, strict: strict, cache: cache)
          return nil if tail.nil?

          rendered_pairs = []
          chain.each do |condition_expr, true_expr|
            condition = expr_to_ruby_cached(condition_expr, diagnostics, strict: strict, cache: cache)
            when_true = expr_to_ruby_cached(true_expr, diagnostics, strict: strict, cache: cache)
            return nil if condition.nil? || when_true.nil?

            rendered_pairs << [condition, when_true]
          end

          return tail if rendered_pairs.empty?

          rendered = +''
          rendered_pairs.each do |condition, when_true|
            rendered << 'mux('
            rendered << condition
            rendered << ', '
            rendered << when_true
            rendered << ', '
          end
          rendered << tail
          rendered << (')' * rendered_pairs.length)
          rendered
        end

        def format_generated_output_dir(out_dir, diagnostics)
          return unless out_dir && Dir.exist?(out_dir)

          return unless syntax_tree_available?(diagnostics)

          ruby_files = Dir.glob(File.join(out_dir, '**', '*.rb')).sort
          ruby_files.each do |path|
            format_ruby_file_with_syntax_tree(path, diagnostics)
          end
        rescue StandardError => e
          diagnostics << Diagnostic.new(
            severity: :warning,
            message: "SyntaxTree formatting failed: #{e.class}: #{e.message}",
            line: nil,
            column: nil,
            op: 'raise.format'
          )
        end

        def syntax_tree_available?(diagnostics)
          return @syntax_tree_loaded if defined?(@syntax_tree_loaded)

          begin
            require 'syntax_tree'
            @syntax_tree_loaded = true
          rescue LoadError
            diagnostics << Diagnostic.new(
              severity: :warning,
              message: 'SyntaxTree gem not available; generated files were not auto-formatted',
              line: nil,
              column: nil,
              op: 'raise.format'
            )
            @syntax_tree_loaded = false
          end
          @syntax_tree_loaded
        end

        def format_ruby_file_with_syntax_tree(path, diagnostics)
          source = File.read(path)
          formatted = if SyntaxTree.respond_to?(:format)
                        SyntaxTree.format(source)
                      else
                        SyntaxTree::Formatter.format(source)
                      end
          return if formatted == source

          File.write(path, formatted)
        rescue StandardError => e
          diagnostics << Diagnostic.new(
            severity: :warning,
            message: "SyntaxTree formatting failed for #{path}: #{e.class}: #{e.message}",
            line: nil,
            column: nil,
            op: 'raise.format'
          )
        end

        def underscore(name)
          name.to_s
              .gsub('::', '_')
              .gsub(/([A-Z]+)([A-Z][a-z])/, '\\1_\\2')
              .gsub(/([a-z\\d])([A-Z])/, '\\1_\\2')
              .tr('.', '_')
              .downcase
              .gsub(/[^a-z0-9_]/, '_')
        end

        def camelize(name)
          tokens = underscore(name).split('_').reject(&:empty?)
          camel = tokens.map(&:capitalize).join
          camel = 'RaisedModule' if camel.empty?
          camel = "M#{camel}" if camel.match?(/\A\d/)
          camel
        end

        def sanitize_name(name)
          value = name.to_s.gsub(/[^A-Za-z0-9_]/, '_')
          value = "_#{value}" if value.empty? || value.match?(/\A\d/)
          value = "_#{value}" if ruby_reserved_word?(value)
          value
        end

        def signal_ref(name)
          ident = sanitize_name(name)
          return ident if ident.match?(/\A[a-z_][a-z0-9_]*\z/)

          "self.send(:#{ident})"
        end

        def ruby_reserved_word?(value)
          reserved = %w[
            BEGIN END alias and begin break case class def defined? do else elsif end ensure false for if in module
            next nil not or redo rescue retry return self super then true undef unless until when while yield
            __FILE__ __LINE__ __ENCODING__
          ]
          reserved.include?(value) || numbered_parameter_identifier?(value)
        end

        def numbered_parameter_identifier?(value)
          value.to_s.match?(/\A_[1-9]\d*\z/)
        end

        def module_texts_by_name(mlir_text)
          package = RHDL::Codegen::CIRCT::ImportCleanup.split_top_level_package(mlir_text)
          return {} unless package

          package.fetch(:entries).each_with_object({}) do |entry, acc|
            name = RHDL::Codegen::CIRCT::ImportCleanup.module_name_for_entry(entry)
            acc[name] = entry.strip if name
          end
        end
      end
    end
  end
end
