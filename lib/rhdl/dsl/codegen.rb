# frozen_string_literal: true

# Codegen DSL for HDL Components
#
# This module provides methods for generating CIRCT/HDL output from components:
# - to_ir: Generate CIRCT MLIR (hw/comb/seq)
# - to_verilog: Generate Verilog via CIRCT MLIR tooling
# - to_circt: Generate CIRCT MLIR (hw/comb/seq)
# - to_firrtl: Generate FIRRTL text from CIRCT IR
#
# These methods work with the behavior, structure, and sequential DSLs to produce
# synthesizable HDL output.

require 'rhdl/support/concern'
require 'rhdl/support/inflections'
require 'set'

module RHDL
  module DSL
    module Codegen
      extend RHDL::Support::Concern

      class_methods do
        # Generate Verilog from the component via CIRCT tooling.
        def to_verilog(top_name: nil)
          to_verilog_via_circt(top_name: top_name)
        end

        # Generate Verilog through CIRCT tooling (DSL -> MLIR -> external export).
        def to_verilog_via_circt(top_name: nil, tool: RHDL::Codegen::CIRCT::Tooling::DEFAULT_VERILOG_EXPORT_TOOL, extra_args: [])
          RHDL::Codegen.verilog_via_circt(
            self,
            top_name: top_name,
            tool: tool,
            extra_args: extra_args
          )
        end

        # Export this component's Ruby source metadata/content
        def to_source(relative_to: nil)
          RHDL::Codegen::Source.component_entry(self, relative_to: relative_to)
        end

        # Export schematic bundle for this component hierarchy
        def to_schematic(sim_ir: nil, runner: nil)
          RHDL::Codegen::Schematic.bundle(
            top_class: self,
            sim_ir: (sim_ir || to_flat_circt_nodes),
            runner: runner
          )
        end

        # Compatibility alias that returns CIRCT MLIR.
        def to_circt(top_name: nil)
          to_ir(top_name: top_name)
        end

        # Explicit MLIR alias that resolves after to_ir definition.
        def to_mlir(top_name: nil, parameters: {})
          to_ir(top_name: top_name, parameters: parameters)
        end

        # Generate FIRRTL text from CIRCT IR for a single module.
        def to_firrtl(top_name: nil)
          RHDL::Codegen::CIRCT::FIRRTL.generate(
            to_circt_nodes(top_name: top_name)
          )
        end

        # Generate CIRCT MLIR for this component hierarchy.
        def to_circt_hierarchy(top_name: nil)
          to_mlir_hierarchy(top_name: top_name)
        end

        # IR-named hierarchy alias to match CIRCT hierarchy export.
        def to_ir_hierarchy(top_name: nil)
          to_circt_hierarchy(top_name: top_name)
        end

        # Backward-compatible misspelling retained by request.
        alias_method :to_ir_heirarchy, :to_ir_hierarchy

        # Compile the complete hierarchy once. Explicit fresh builds exercise
        # the raised DSL without borrowing source text or imported operations.
        def to_circt_design(top_name: nil, parameters: {}, core_mlir_path: nil, fresh: false)
          RHDL::Codegen::CIRCT::Design.compile(
            self, top_name: top_name, parameters: parameters, core_mlir_path: core_mlir_path, fresh: fresh
          )
        end

        def to_firrtl_hierarchy(top_name: nil, parameters: {})
          to_circt_design(top_name: top_name, parameters: parameters).firrtl
        end

        def to_mlir_hierarchy(top_name: nil, parameters: {}, core_mlir_path: nil, fresh: false)
          to_circt_design(top_name: top_name, parameters: parameters, core_mlir_path: core_mlir_path, fresh: fresh).mlir
        end

        # Returns true if this module's raw MLIR text has the broken
        # clock-as-data-selector pattern where circt-verilog lowered clocked
        # logic to `seq.compreg`/`seq.firreg` with `comb.mux %clk` or
        # `comb.mux %CLK` feeding the next-state path. These modules need to be
        # regenerated from their operations before compilation.
        def module_text_needs_regeneration?(text)
          text.match?(/\bseq\.(?:compreg|firreg)\b/) && text.match?(/comb\.mux\s+%clk\b/i)
        end

        # Extract individual hw.module blocks from a raw MLIR file.
        def extract_module_texts_from_mlir(path)
          return {} unless path && File.file?(path)

          texts = {}
          current_name = nil
          current_lines = []
          depth = 0

          File.foreach(path) do |line|
            if current_name.nil?
              if (m = line.match(/\A\s*hw\.module(?:\s+\w+)*\s+@(\w+)\s*\(/))
                current_name = m[1]
                current_lines = [line]
                depth = line.count('{') - line.count('}')
              end
            else
              current_lines << line
              depth += line.count('{') - line.count('}')
              if depth <= 0
                texts[current_name] = sanitize_hw_constant_literals_for_mlir(current_lines.join)
                current_name = nil
                current_lines = []
              end
            end
          end

          texts
        end

        def sanitize_hw_constant_literals_for_mlir(text)
          text.gsub(/hw\.constant\s+(-?\d+)(\s*:\s*i(\d+))/) do
            literal = Regexp.last_match(1).to_i
            width = Regexp.last_match(3).to_i
            modulus = 1 << width
            wrapped = literal % modulus
            sign_bit = 1 << (width - 1)
            canonical = wrapped < sign_bit ? wrapped : wrapped - modulus
            "hw.constant #{canonical}#{Regexp.last_match(2)}"
          end
        end

        # Returns the Verilog module name for this component
        # Derived from the class's full module path, filtering out RHDL/HDL/Examples namespaces
        # Examples:
        #   RHDL::HDL::RAM => "ram"
        #   RHDL::Examples::MOS6502::ALU => "mos6502_alu"
        #   RHDL::Examples::RISCV::Decoder => "riscv_decoder"
        # @return [String] The module name used in generated Verilog
        def verilog_module_name
          parts = self.name.split('::')
          # Filter out RHDL, HDL, and Examples namespace modules
          filtered = parts.reject { |p| %w[RHDL HDL Examples].include?(p) }
          # Convert each part to snake_case and join with underscore
          filtered.map { |p| p.underscore }.join('_')
        end

        # Collect all unique sub-module classes used by this component (recursively)
        # @return [Array<Class>] Array of component classes
        def collect_submodule_classes(collected = Set.new)
          return collected.to_a unless respond_to?(:_instance_defs)

          _instance_defs.each do |inst_def|
            component_class = inst_def[:component_class]
            next if collected.include?(component_class)

            collected.add(component_class)
            # Recursively collect from sub-modules if they have instances
            if component_class.respond_to?(:_instance_defs)
              component_class.collect_submodule_classes(collected)
            end
          end
          collected.to_a
        end

        # Collect unique sub-module classes with representative parameter overrides.
        # If a submodule is instantiated multiple times, first-seen parameters win.
        def collect_submodule_specs(collected = {})
          return collected unless respond_to?(:_instance_defs)

          _instance_defs.each do |inst_def|
            component_class = inst_def[:component_class]
            collected[component_class] ||= (inst_def[:parameters] || {})

            if component_class.respond_to?(:collect_submodule_specs)
              component_class.collect_submodule_specs(collected)
            end
          end

          collected
        end

        # Generate Verilog for this component and all its sub-modules
        # Returns a single string with all module definitions
        # @param top_name [String] Optional name override for top module
        # @return [String] Complete Verilog with all module definitions
        def to_verilog_hierarchy(top_name: nil)
          # `to_verilog` already exports hierarchical MLIR through CIRCT tooling.
          # Re-invoking `to_verilog` on each submodule duplicates module definitions.
          to_verilog(top_name: top_name)
        end

        def to_flat_circt_nodes(top_name: nil, prefix: '', parameters: {}, fresh: false)
          to_circt_design(top_name: top_name, parameters: parameters, fresh: fresh).flat(prefix: prefix)
        end

        def to_circt_runtime_json(top_name: nil, prefix: '', parameters: {}, fresh: false)
          to_circt_design(top_name: top_name, parameters: parameters, fresh: fresh).runtime_json(prefix: prefix)
        end

        # Single-module exports regenerate the DSL, including raised components.
        def to_circt_nodes(top_name: nil, parameters: {})
          to_circt_design(top_name: top_name, parameters: parameters, fresh: true).top
        end

        def build_circt_module(top_name: nil, parameters: {}, children: {}, memory_data: {})
          name = top_name || verilog_module_name
          resolved_params = resolve_codegen_parameters(parameters)

          # Imported/generated DSL can occasionally contain duplicated port
          # declarations with identical name/direction pairs. Keep the first
          # declaration to produce valid CIRCT module signatures.
          deduped_port_defs = []
          seen_port_keys = {}
          _port_defs.each do |p|
            key = [p[:name].to_s, p[:direction].to_s]
            next if seen_port_keys[key]

            seen_port_keys[key] = true
            deduped_port_defs << p
          end

          ports = deduped_port_defs.map do |p|
            raw_width = p[:width]
            resolved_width = raw_width.is_a?(Symbol) ? (resolved_params[raw_width] || 1) : raw_width
            RHDL::Codegen::CIRCT::IR::Port.new(
              name: p[:name],
              direction: p[:direction],
              width: resolved_width,
              default: p[:default].nil? ? nil : evaluate_port_default(
                p[:default], resolved_params: resolved_params, resolved_width: resolved_width
              )
            )
          end

          behavior_result = behavior_to_circt_assigns(parameters: resolved_params)
          assigns = behavior_result[:assigns].dup

          seq_state = circt_sequential_state(resolved_params)
          processes = seq_state[:processes]
          reset_vals = seq_state[:reset_values]

          instance_port_info = build_instance_port_info(children)

          instance_driven_signals = Set.new
          signal_assigns = []
          _connection_defs.each do |conn|
            source, dest = conn[:source], conn[:dest]
            if source.is_a?(Array) && source.length == 2 && dest.is_a?(Symbol)
              instance_driven_signals.add(dest)
              src_inst, src_port = source
              src_wire = "#{src_inst}__#{src_port}"
              src_width = instance_port_info[[src_inst, src_port]]&.dig(:width) || find_signal_width(dest, resolved_params)
              signal_assigns << RHDL::Codegen::CIRCT::IR::Assign.new(
                target: dest.to_s,
                expr: RHDL::Codegen::CIRCT::IR::Signal.new(name: src_wire, width: src_width)
              )
            elsif source.is_a?(Symbol) && dest.is_a?(Symbol)
              source_width = find_signal_width(source, resolved_params)
              signal_assigns << RHDL::Codegen::CIRCT::IR::Assign.new(
                target: dest.to_s,
                expr: RHDL::Codegen::CIRCT::IR::Signal.new(name: source.to_s, width: source_width)
              )
            end
          end
          assigns.concat(signal_assigns)

          instance_output_nets = []
          _instance_defs.each do |inst_def|
            inst_def[:connections].each_key do |port_name|
              info = instance_port_info[[inst_def[:name], port_name]]
              next unless info && info[:direction] == :out

              instance_output_nets << RHDL::Codegen::CIRCT::IR::Net.new(
                name: "#{inst_def[:name]}__#{port_name}",
                width: info[:width]
              )
            end
          end

          assign_driven_signals = Set.new
          assigns.each do |assign|
            assign_driven_signals.add(assign.target.to_sym)
          end

          regs = []
          instance_nets = []
          signal_names = Set.new
          _signals(resolved_params).each do |signal|
            signal_names.add(signal.name)
            should_be_net = instance_driven_signals.include?(signal.name) || assign_driven_signals.include?(signal.name)

            if should_be_net
              instance_nets << RHDL::Codegen::CIRCT::IR::Net.new(name: signal.name, width: signal.width)
            else
              reset_value = reset_vals[signal.name]
              regs << RHDL::Codegen::CIRCT::IR::Reg.new(name: signal.name, width: signal.width, reset_value: reset_value)
            end
          end

          reset_vals.each do |reg_name, reset_value|
            next if signal_names.include?(reg_name)

            port = ports.find { |p| p.name == reg_name }
            width = port ? port.width : 8
            regs << RHDL::Codegen::CIRCT::IR::Reg.new(name: reg_name, width: width, reset_value: reset_value)
          end

          wires = behavior_result[:wires]
          nets = (wires + instance_nets + instance_output_nets).uniq { |net| net.name.to_s }

          instances = structure_to_circt_instances

          memories = []
          write_ports = []
          sync_read_ports = []
          if respond_to?(:_memories) && !_memories.empty?
            memory_ir = memory_dsl_to_circt(memory_data, resolved_params)
            memories = memory_ir[:memories]
            write_ports = memory_ir[:write_ports]
            sync_read_ports = Array(memory_ir[:sync_read_ports])
            assigns.concat(memory_ir[:assigns])
          end

          RHDL::Codegen::CIRCT::IR::ModuleOp.new(
            name: name,
            ports: ports,
            nets: nets,
            regs: regs,
            assigns: assigns,
            processes: processes,
            instances: instances,
            memories: memories,
            write_ports: write_ports,
            sync_read_ports: sync_read_ports,
            parameters: resolved_params
          )
        end

        def circt_sequential_state(parameters)
          return { processes: [], sequential_targets: Set.new, reset_values: {} } unless respond_to?(:execute_sequential_for_synthesis)

          sequential_irs = Array(execute_sequential_for_synthesis(parameters: parameters)).compact
          return { processes: [], sequential_targets: Set.new, reset_values: {} } if sequential_irs.empty?

          processes = sequential_irs.each_with_index.map do |seq_ir, index|
            circt_process_from_sequential_ir(seq_ir, parameters, index: index)
          end
          sequential_targets = Set.new(
            sequential_irs.flat_map do |seq_ir|
              seq_ir.assignments.map { |assignment| assignment.target.to_sym } + Array(seq_ir.reset_values).map { |name, _| name.to_sym }
            end
          )
          reset_values = sequential_irs.each_with_object({}) do |seq_ir, acc|
            Array(seq_ir.reset_values).each do |name, value|
              acc[name.to_sym] = value
            end
          end

          {
            processes: processes,
            sequential_targets: sequential_targets,
            reset_values: reset_values
          }
        end

        def circt_process_from_sequential_ir(seq_ir, parameters, index: 0)
          normal_statements = seq_ir.assignments.map do |assign|
            RHDL::Codegen::CIRCT::IR::SeqAssign.new(
              target: assign.target,
              expr: assign.expr
            )
          end

          statements = if seq_ir.reset
            reset_signal = RHDL::Codegen::CIRCT::IR::Signal.new(name: seq_ir.reset, width: 1)
            reset_statements = Array(seq_ir.reset_values).map do |name, value|
              RHDL::Codegen::CIRCT::IR::SeqAssign.new(
                target: name,
                expr: RHDL::Codegen::CIRCT::IR::Literal.new(
                  value: value,
                  width: sequential_target_width(name, parameters)
                )
              )
            end

            if RHDL::DSL::Sequential.active_low_reset_name?(seq_ir.reset)
              [RHDL::Codegen::CIRCT::IR::If.new(
                condition: reset_signal,
                then_statements: normal_statements,
                else_statements: reset_statements
              )]
            else
              [RHDL::Codegen::CIRCT::IR::If.new(
                condition: reset_signal,
                then_statements: reset_statements,
                else_statements: normal_statements
              )]
            end
          else
            normal_statements
          end

          RHDL::Codegen::CIRCT::IR::Process.new(
            name: (index.zero? ? :seq_logic : :"seq_logic_#{index}"),
            statements: statements,
            clocked: true,
            clock: seq_ir.clock,
            reset: seq_ir.reset,
            reset_active_low: !!(seq_ir.reset && RHDL::DSL::Sequential.active_low_reset_name?(seq_ir.reset)),
            reset_values: seq_ir.reset_values.dup
          )
        end

        def sequential_target_width(target_name, parameters)
          target = target_name.to_sym

          port = _ports(parameters).find { |entry| entry.name.to_sym == target }
          return port.width if port

          signal = _signals(parameters).find { |entry| entry.name.to_sym == target }
          return signal.width if signal

          8
        end

        def build_instance_port_info(children)
          info = {}
          children.each do |name, child|
            child.ports.each do |port|
              info[[name.to_sym, port.name.to_sym]] = { direction: port.direction, width: port.width }
            end
          end
          info
        end

        def resolve_child_parameters(instance, parent)
          instance.fetch(:parameters, {}).transform_values do |value|
            value.is_a?(Symbol) ? parent.fetch(value, value) : value
          end
        end

        def resolve_codegen_parameters(parameters)
          resolved = _parameter_defs.reject { |_, default| default.is_a?(Proc) }.merge(parameters)
          context = nil
          _parameter_defs.each do |name, default|
            next if resolved.key?(name)

            context ||= Object.new
            resolved.each { |key, value| context.instance_variable_set(:"@#{key}", value) }
            resolved[name] = context.instance_exec(&default)
          end
          resolved.transform_values { |value| copy_parameter_value(value) }
        end

        def copy_parameter_value(value)
          case value
          when String then value.dup
          when Array then value.map { |item| copy_parameter_value(item) }
          when Hash then value.transform_values { |item| copy_parameter_value(item) }
          else value
          end
        end

        def evaluate_port_default(default_value, resolved_params:, resolved_width:)
          return default_value.to_i unless default_value.is_a?(Proc)

          eval_context = Object.new
          resolved_params.each do |key, value|
            eval_context.instance_variable_set(:"@#{key}", value)
          end

          result =
            case default_value.arity
            when 0
              eval_context.instance_exec(&default_value)
            when 1
              eval_context.instance_exec(resolved_width, &default_value)
            else
              eval_context.instance_exec(resolved_width, resolved_params, &default_value)
            end

          result.to_i
        end

        def to_ir(top_name: nil, parameters: {})
          to_circt_design(top_name: top_name, parameters: parameters, fresh: true).top_mlir
        end

        # A changed DSL declaration invalidates both the imported nodes and
        # the optional source text. The latter must also match the selected file.
        def circt_declaration_signature
          [
            _port_defs, _signal_defs, _parameter_defs, _instance_defs, _connection_defs,
            @_behavior_block, @_sequential_blocks, @_memories, @_sync_writes, @_async_reads, @_sync_reads
          ].hash
        end

        def cached_imported_circt_module(top_name:, parameters:)
          return unless parameters.empty? && @_raised_from_imported_circt
          return if @_circt_import_signature && @_circt_import_signature != circt_declaration_signature

          base = instance_variable_get(:@_imported_circt_module)
          return nil unless base
          base_text = instance_variable_get(:@_imported_circt_module_text)
          return nil if base_text && module_text_needs_regeneration?(base_text)

          imported_module_with_name(base, top_name)
        end

        def imported_module_with_name(base, top_name)
          desired_name = top_name ? top_name.to_s : base.name.to_s
          return base if desired_name == base.name.to_s

          base.with(name: desired_name)
        end

        def mlir_hierarchy_entry(source_module_texts:, top_name: nil, parameters: {}, children: {}, memory_data: {})
          source_text = source_backed_mlir_text_for_hierarchy_export(
            source_module_texts: source_module_texts,
            top_name: top_name,
            parameters: parameters
          )
          mod = cached_imported_circt_module(top_name: top_name, parameters: parameters)
          mod ||= build_circt_module(top_name: top_name, parameters: parameters, children: children, memory_data: memory_data)
          [mod, source_text]
        end

        def source_backed_mlir_text_for_hierarchy_export(source_module_texts:, top_name: nil, parameters: {})
          return nil if source_module_texts.nil? || source_module_texts.empty?
          return nil unless parameters.nil? || parameters.empty?

          imported_module = cached_imported_circt_module(top_name: nil, parameters: parameters)
          return nil unless imported_module

          source_name = imported_module.name.to_s
          source_text = source_module_texts[source_name]
          return nil unless source_text && @_imported_circt_module_text
          original = sanitize_hw_constant_literals_for_mlir(@_imported_circt_module_text)
          return nil unless source_text.strip == original.strip

          normalized_text = source_text.gsub(/\bhw\.module\s+private\s+@/, 'hw.module @').strip
          return nil if module_text_needs_regeneration?(normalized_text)

          desired_name = top_name ? top_name.to_s : source_name
          return normalized_text if desired_name == source_name

          header = /
            ^
            (?<prefix>\s*(?:hw|sv)\.module(?:\s+\w+)*\s+)
            @#{Regexp.escape(source_name)}
            (?=[(<\s])
          /x
          normalized_text.sub(header, "\\k<prefix>@#{desired_name}")
        end

        # Generate CIRCT IR from Memory DSL definitions
        def memory_dsl_to_circt(memory_data = {}, parameters = {})
          memories = []
          assigns = []
          write_ports = []

          mem_defs = _memories

          # Generate Memory IR nodes
          mem_defs.each do |mem_name, mem_def|
            initial = memory_data.fetch(mem_name, mem_def.initial_values)
            if mem_defs.size == 1 && !memory_data.key?(mem_name) && parameters[:contents].is_a?(Array)
              initial = initial.dup
              contents = parameters[:contents].first(mem_def.depth)
              initial[0, contents.size] = contents
            end
            memories << RHDL::Codegen::CIRCT::IR::Memory.new(
              name: mem_name,
              depth: mem_def.depth,
              width: mem_def.width,
              read_ports: [],
              write_ports: [],
              initial_data: initial&.dup
            )
          end

          # Generate async read assigns
          if respond_to?(:_async_reads)
            _async_reads.each do |read_def|
              mem_def = mem_defs[read_def.memory]
              addr_width = mem_def&.addr_width || 8
              data_width = mem_def&.width || 8

              read_expr = RHDL::Codegen::CIRCT::IR::MemoryRead.new(
                memory: read_def.memory,
                addr: RHDL::Codegen::CIRCT::IR::Signal.new(name: read_def.addr, width: addr_width),
                width: data_width
              )

              # Wrap in mux if enable is specified
              if read_def.enable
                read_expr = RHDL::Codegen::CIRCT::IR::Mux.new(
                  condition: RHDL::Codegen::CIRCT::IR::Signal.new(name: read_def.enable, width: 1),
                  when_true: read_expr,
                  when_false: RHDL::Codegen::CIRCT::IR::Literal.new(value: 0, width: data_width),
                  width: data_width
                )
              end

              assigns << RHDL::Codegen::CIRCT::IR::Assign.new(target: read_def.output, expr: read_expr)
            end
          end

          # Generate sync write ports
          if respond_to?(:_sync_writes)
            _sync_writes.each do |write_def|
              mem_def = mem_defs[write_def.memory]
              addr_width = mem_def&.addr_width || 8
              data_width = mem_def&.width || 8

              # Handle enable as expression or simple signal
              enable_ir = if write_def.enable_is_expression?
                           write_def.enable_to_ir({})
                         else
                           RHDL::Codegen::CIRCT::IR::Signal.new(name: write_def.enable, width: 1)
                         end

              write_ports << RHDL::Codegen::CIRCT::IR::MemoryWritePort.new(
                memory: write_def.memory,
                clock: write_def.clock,
                addr: RHDL::Codegen::CIRCT::IR::Signal.new(name: write_def.addr, width: addr_width),
                data: RHDL::Codegen::CIRCT::IR::Signal.new(name: write_def.data, width: data_width),
                enable: enable_ir
              )
            end
          end

          # Generate sync read ports
          sync_read_ports = []
          if respond_to?(:_sync_reads)
            _sync_reads.each do |read_def|
              mem_def = mem_defs[read_def.memory]
              addr_width = mem_def&.addr_width || 8

              # Handle enable as expression or simple signal
              enable_ir = if read_def.enable_is_expression?
                           read_def.enable_to_ir({})
                         elsif read_def.enable
                           RHDL::Codegen::CIRCT::IR::Signal.new(name: read_def.enable, width: 1)
                         else
                           nil
                         end

              sync_read_ports << RHDL::Codegen::CIRCT::IR::MemorySyncReadPort.new(
                memory: read_def.memory,
                clock: read_def.clock,
                addr: RHDL::Codegen::CIRCT::IR::Signal.new(name: read_def.addr, width: addr_width),
                data: read_def.output.to_s,
                enable: enable_ir
              )
            end
          end

          { memories: memories, assigns: assigns, write_ports: write_ports, sync_read_ports: sync_read_ports }
        end

        # Generate CIRCT instances from structure definitions
        def structure_to_circt_instances
          _instance_defs.map do |inst_def|
            component_class = inst_def[:component_class]
            # Build a map of port names to directions from the component class
            port_directions = {}
            if component_class.respond_to?(:_port_defs)
              component_class._port_defs.each do |port_def|
                port_directions[port_def[:name]] = port_def[:direction]
              end
            end

            connections = inst_def[:connections].map do |port_name, signal|
              direction = port_directions[port_name] || :in
              # For output ports, use intermediate wire name instead of parent signal
              # This prevents BLKANDNBLK errors where output is driven by both
              # instance port and assign statement
              signal_name = if direction == :out
                              "#{inst_def[:name]}__#{port_name}"
                            elsif signal.is_a?(Array) && signal.length == 2
                              # Instance-to-instance connection: [:src_inst, :src_port]
                              "#{signal[0]}__#{signal[1]}"
                            else
                              signal.to_s
                            end
              RHDL::Codegen::CIRCT::IR::PortConnection.new(
                port_name: port_name,
                signal: signal_name,
                direction: direction
              )
            end

            RHDL::Codegen::CIRCT::IR::Instance.new(
              name: inst_def[:name].to_s,
              module_name: inst_def[:module_name],
              connections: connections,
              parameters: inst_def[:parameters]
            )
          end
        end

        # Find the width of a signal by checking ports and internal signals
        def find_signal_width(signal_name, parameters)
          # Check ports first
          port = _ports(parameters).find { |p| p.name == signal_name }
          return port.width if port

          # Check internal signals
          sig = _signals(parameters).find { |s| s.name == signal_name }
          return sig.width if sig

          # Default to 1 if not found
          1
        end

        # Generate CIRCT assigns and wire declarations from the behavior block.
        # @param parameters [Hash] Instance parameters for parameterized widths
        def behavior_to_circt_assigns(parameters: {})
          return { assigns: [], wires: [] } unless behavior_defined?

          ctx = RHDL::Synth::Context.new(self, parameters: parameters)
          ctx.evaluate(&@_behavior_block.block)
          {
            assigns: ctx.to_ir_assigns,
            wires: ctx.wire_declarations
          }
        end
      end
    end
  end
end
