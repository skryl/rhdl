# frozen_string_literal: true
require 'set'
require 'timeout'

module RHDL
  module Codegen
    module CIRCT
      Diagnostic = Struct.new(:severity, :message, :line, :column, :op, keyword_init: true)

      class ImportResult
        attr_reader :modules, :diagnostics, :module_spans, :op_census, :module_diagnostics

        # All executable data comes from the verified operation graph. The
        # human-readable report also records offsets in the original input.
        def self.from_design(design)
          counts = Hash.new(0)
          design.definitions.each_value do |definition|
            counts[definition.kind] += 1
            definition.operations.each { |op| counts[op.name] += 1 }
          end
          spans = report_spans(design.mlir)
          # A mixed HDL inventory can contain submodules that are not
          # reachable from the simulation top. Raise each definition once.
          selected = design.typed_modules.to_h { |mod| [mod.name.to_s, mod] }
          modules = design.definitions.values.reject(&:external?).map do |definition|
            selected.fetch(definition.name) do
              TypedView.new(design.definitions, definition.name, local: true).build
            end
          end
          new(modules: modules, module_spans: spans, op_census: counts)
        rescue TypedView::Unsupported => error
          diagnostic = Diagnostic.new(severity: :error, message: error.message, op: error.operation || 'raise.typed_view')
          new(modules: [], diagnostics: [diagnostic], module_spans: spans, op_census: counts)
        end

        # This optional decoration is used only by CLI reports. A different
        # assembly layout, or absent positions, cannot change a hardware view.
        def self.report_spans(source)
          result = {}
          active = nil
          source.each_line.with_index(1) do |line, index|
            if (match = line.match(/\A(\s*)hw\.module\s+(?:private\s+)?@([\w.$-]+)/))
              active = match
              result[match[2]] = { start_line: index, end_line: nil }
            end
            next unless active
            next unless line.start_with?(active[1] + '}') || (active == match && line.include?('hw.output') && line.include?('}'))

            result[active[2]][:end_line] = index
            active = nil
          end
          result
        end
        private_class_method :report_spans

        def initialize(modules:, diagnostics: [], module_spans: {}, op_census: {}, module_diagnostics: {})
          @modules = modules
          @diagnostics = diagnostics
          @module_spans = module_spans
          @op_census = op_census
          @module_diagnostics = module_diagnostics
        end

        def success?
          @diagnostics.none? { |d| d.severity.to_s == 'error' }
        end
      end

      module Import
        module_function

        # Interpolated token patterns are constants. Compile them once (/o)
        # instead of rebuilding the same regex for every loop iteration.
        SSA_TOKEN_PATTERN = '%[A-Za-z0-9_$.\\-]+'
        LLHD_VALUE_TOKEN_PATTERN = '%[A-Za-z0-9_$.\\-]+(?:#\\d+)?'
        ARRAY_TYPE_PATTERN = /!hw\.array<(?<len>\d+)xi(?<width>\d+)>/
        LLHD_ARRAY_TYPE_PATTERN = /<\s*!hw\.array<(?<len>\d+)xi(?<width>\d+)>\s*>/
        FIRMEM_TYPE_TEXT_PATTERN = '<\s*\d+\s*x\s*\d+(?:\s*,\s*mask\s+\d+)?\s*>'
        FIRMEM_TYPE_PATTERN = /<\s*(?<depth>\d+)\s*x\s*(?<width>\d+)(?:\s*,\s*mask\s+(?<mask>\d+))?\s*>/

        ArrayValue = Struct.new(:elements, :length, :element_width, keyword_init: true) do
          def width
            length.to_i * element_width.to_i
          end
        end
        InitialDrive = Struct.new(:name, :value, :enable, :line, keyword_init: true)
        ArrayMeta = Struct.new(:token, :name, :length, :element_width, keyword_init: true)
        ArrayElementRef = Struct.new(:array_token, :array_name, :length, :element_width, :index_expr, keyword_init: true)
        ArrayForwardRef = Struct.new(:token, :name, :length, :element_width, :valid_words, :read_latency, keyword_init: true) do
          def width
            length.to_i * element_width.to_i
          end
        end
        ArrayWriteCandidate = Struct.new(
          :base_value,
          :base_token,
          :base_name,
          :index_expr,
          :new_element,
          :length,
          :element_width,
          :enable_expr,
          :clear_expr,
          :hold_token,
          :hold_name,
          keyword_init: true
        ) do
          def width
            length.to_i * element_width.to_i
          end
        end
        class DeferredArrayRead < IR::Expr
          attr_reader :base_token, :base_name, :addr, :length, :element_width

          def initialize(base_token:, base_name:, addr:, length:, element_width:)
            @base_token = base_token
            @base_name = base_name
            @addr = addr
            @length = length
            @element_width = element_width
            super(width: element_width.to_i)
          end
        end

        # Compatibility for partial CLI output. Older libraries can omit
        # declarations, request a missing top, or contain independent roots.
        # These reports never supply an executable Design. A real verifier
        # error on a complete design must still be reported to the caller.
        def partial_report(text, error:, strict:, top:, extern_modules:)
          raise error if text.b.start_with?("ML\xefR".b)

          result = from_mlir(text, strict: strict, top: top, extern_modules: extern_modules)
          return result if error.message.match?(/Expected a single top|Unknown CIRCT top/)
          return result if result.diagnostics.any? { |diag| diag.op == 'import.closure' }

          names = result.modules.map { |mod| mod.name.to_s }
          unresolved = result.modules.flat_map(&:instances).map { |inst| inst.module_name.to_s } - names
          return result if unresolved.any? && (unresolved - extern_modules.map(&:to_s)).empty?

          raise error
        end

        def from_mlir(text, strict: false, top: nil, extern_modules: [], resolve_forward_refs: true,
                      llhd_only: false)
          previous_array_elements_cache = Thread.current[:rhdl_circt_import_array_elements_cache]
          previous_literal_cache = Thread.current[:rhdl_circt_import_literal_cache]
          previous_signal_cache = Thread.current[:rhdl_circt_import_signal_cache]
          previous_expr_signature_cache = Thread.current[:rhdl_circt_import_expr_signature_cache]
          previous_expr_signature_active = Thread.current[:rhdl_circt_import_expr_signature_active]
          previous_simplify_expr_cache = Thread.current[:rhdl_circt_import_simplify_expr_cache]
          previous_simplify_expr_active = Thread.current[:rhdl_circt_import_simplify_expr_active]
          previous_expr_equivalent_cache = Thread.current[:rhdl_circt_import_expr_equivalent_cache]
          previous_llhd_block_state_tokens = Thread.current[:rhdl_circt_import_llhd_block_state_tokens]
          previous_unresolved = Thread.current[:rhdl_circt_unresolved]
          previous_forward_refs_seen = Thread.current[:rhdl_circt_import_forward_refs_seen]
          previous_llhd_only = Thread.current[:rhdl_circt_import_llhd_only]
          Thread.current[:rhdl_circt_import_array_elements_cache] = {}
          Thread.current[:rhdl_circt_import_literal_cache] = {}
          Thread.current[:rhdl_circt_import_signal_cache] = {}
          Thread.current[:rhdl_circt_import_expr_signature_cache] = {}
          Thread.current[:rhdl_circt_import_expr_signature_active] = {}
          Thread.current[:rhdl_circt_import_simplify_expr_cache] = {}
          Thread.current[:rhdl_circt_import_simplify_expr_active] = {}
          Thread.current[:rhdl_circt_import_expr_equivalent_cache] = {}
          Thread.current[:rhdl_circt_import_llhd_block_state_tokens] = {}
          Thread.current[:rhdl_circt_import_forward_refs_seen] = false
          Thread.current[:rhdl_circt_import_llhd_only] = !!llhd_only

          diagnostics = []
          modules = []
          module_spans = {}
          lines = text.lines
          idx = 0
          census = op_census(text)

          while idx < lines.length
            header = parse_module_header(lines, idx, diagnostics)
            unless header
              idx += 1
              next
            end
            unless header[:valid]
              idx = header[:next_idx]
              next
            end

            reset_module_scoped_import_caches!

            mod_name = header[:name]
            module_parameters = parse_module_parameters(header[:params], diagnostics, header[:line_no])
            if header[:directional_ports]
              input_ports = parse_input_ports(header[:inputs], diagnostics, header[:line_no], directional: true)
              output_ports = parse_output_ports(header[:inputs], diagnostics, header[:line_no], directional: true)
            else
              input_ports = parse_input_ports(header[:inputs], diagnostics, header[:line_no])
              output_ports = parse_output_ports(header[:outputs], diagnostics, header[:line_no])
            end
            value_map = seed_value_map(input_ports)
            array_meta = {}
            array_element_refs = {}
            assigns = []
            regs = []
            nets = []
            processes = []
            instances = []
            memories = []
            write_ports = []
            sync_read_ports = []
            module_start_line = header[:line_no]

            idx = header[:next_idx]
            body_depth = 1
            Thread.current[:rhdl_circt_import_forward_refs_seen] = false
            process_results = {}
            signal_seeds = {}
            initial_drives = []
            forward_refs = {}
            Thread.current[:rhdl_circt_unresolved] = forward_refs
            while idx < lines.length && body_depth.positive?
              body_raw = lines[idx]
              body = body_raw.strip

              if body == '}'
                body_depth -= 1
                idx += 1
                next
              end

              if body.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*scf\.if\b/o)
                consumed = parse_scf_if_block(
                  lines,
                  idx,
                  value_map: value_map,
                  array_meta: array_meta,
                  array_element_refs: array_element_refs,
                  diagnostics: diagnostics,
                  line_no: idx + 1,
                  strict: strict
                )
                if consumed
                  body_depth += brace_delta(lines, idx, consumed)
                  idx += consumed
                  next
                end
              end

              if (resultful_process = parse_resultful_llhd_process_header(body))
                process_results[resultful_process[:token]] = resultful_process[:count]
                process_lines, consumed = collect_braced_block(lines, idx)
                drive_lines, drive_consumed = collect_resultful_llhd_drive_lines(
                  lines,
                  start_idx: idx + consumed,
                  process_token: resultful_process[:token]
                )
                handled = parse_resultful_llhd_process_block(
                  process_token: resultful_process[:token],
                  signal_seeds: signal_seeds, initial_drives: initial_drives,
                  process_lines: process_lines,
                  drive_lines: drive_lines,
                  value_map: value_map,
                  array_meta: array_meta,
                  array_element_refs: array_element_refs,
                  assigns: assigns,
                  regs: regs,
                  nets: nets,
                  memories: memories,
                  write_ports: write_ports,
                  sync_read_ports: sync_read_ports,
                  processes: processes,
                  instances: instances,
                  input_ports: input_ports,
                  output_ports: output_ports,
                  diagnostics: diagnostics,
                  line_no: idx + 1,
                  strict: strict
                )

                if handled
                  body_depth += brace_delta(lines, idx, consumed + drive_consumed)
                  idx += consumed + drive_consumed
                  next
                end
              end

              if llhd_process_opener?(body)
                process_lines, consumed = collect_braced_block(lines, idx)
                handled = parse_llhd_process_block(
                  process_lines,
                  value_map: value_map,
                  array_meta: array_meta,
                  array_element_refs: array_element_refs,
                  assigns: assigns,
                  regs: regs,
                  nets: nets,
                  processes: processes,
                  input_ports: input_ports,
                  output_ports: output_ports,
                  diagnostics: diagnostics,
                  line_no: idx + 1,
                  strict: strict
                )

                unless handled
                  handled = parse_llhd_combinational_block(
                    process_lines,
                    value_map: value_map,
                    array_meta: array_meta,
                    array_element_refs: array_element_refs,
                    assigns: assigns,
                    regs: regs,
                    nets: nets,
                    input_ports: input_ports,
                    output_ports: output_ports,
                    diagnostics: diagnostics,
                    line_no: idx + 1,
                    strict: strict
                  )
                end

                unless handled
                  process_lines.each_with_index do |process_line, offset|
                    parse_body_line(
                      process_line.to_s.strip,
                      value_map: value_map,
                      array_meta: array_meta,
                      array_element_refs: array_element_refs,
                      assigns: assigns,
                      regs: regs,
                      nets: nets,
                      memories: memories,
                      write_ports: write_ports,
                      sync_read_ports: sync_read_ports,
                      processes: processes,
                      instances: instances,
                      output_ports: output_ports,
                      diagnostics: diagnostics,
                      line_no: idx + offset + 1,
                      strict: strict
                    )
                  end
                end

                body_depth += brace_delta(lines, idx, consumed)
                idx += consumed
                next
              end

              if body.match?(/\Allhd\.combinational\s*\{\z/)
                process_lines, consumed = collect_braced_block(lines, idx)
                handled = parse_llhd_combinational_block(
                  process_lines,
                  value_map: value_map,
                  array_meta: array_meta,
                  array_element_refs: array_element_refs,
                  assigns: assigns,
                  regs: regs,
                  nets: nets,
                  input_ports: input_ports,
                  output_ports: output_ports,
                  diagnostics: diagnostics,
                  line_no: idx + 1,
                  strict: strict
                )

                unless handled
                  process_lines.each_with_index do |process_line, offset|
                    parse_body_line(
                      process_line.to_s.strip,
                      value_map: value_map,
                      array_meta: array_meta,
                      array_element_refs: array_element_refs,
                      assigns: assigns,
                      regs: regs,
                      nets: nets,
                      memories: memories,
                      write_ports: write_ports,
                      sync_read_ports: sync_read_ports,
                      processes: processes,
                      instances: instances,
                      output_ports: output_ports,
                      diagnostics: diagnostics,
                      line_no: idx + offset + 1,
                      strict: strict
                    )
                  end
                end

                body_depth += brace_delta(lines, idx, consumed)
                idx += consumed
                next
              end

              if body.include?('hw.instance')
                combined, consumed = collect_multiline_instance(lines, idx)
                parse_body_line(
                  combined,
                  value_map: value_map,
                  array_meta: array_meta,
                  array_element_refs: array_element_refs,
                  assigns: assigns,
                  regs: regs,
                  nets: nets,
                  memories: memories,
                  write_ports: write_ports,
                  sync_read_ports: sync_read_ports,
                  processes: processes,
                  instances: instances,
                  output_ports: output_ports,
                  diagnostics: diagnostics,
                  line_no: idx + 1,
                  strict: strict
                )
                body_depth += brace_delta(lines, idx, consumed)
                idx += consumed
                next
              end

              if body.start_with?('hw.output') && !body.include?(':')
                combined, consumed = collect_multiline_output(lines, idx)
                parse_body_line(
                  combined,
                  value_map: value_map,
                  array_meta: array_meta,
                  array_element_refs: array_element_refs,
                  assigns: assigns,
                  regs: regs,
                  nets: nets,
                  memories: memories,
                  write_ports: write_ports,
                  sync_read_ports: sync_read_ports,
                  processes: processes,
                  instances: instances,
                  output_ports: output_ports,
                  diagnostics: diagnostics,
                  line_no: idx + 1,
                  strict: strict
                )
                body_depth += brace_delta(lines, idx, consumed)
                idx += consumed
                next
              end

              parse_body_line(
                body,
                signal_seeds: signal_seeds,
                value_map: value_map,
                array_meta: array_meta,
                array_element_refs: array_element_refs,
                assigns: assigns,
                regs: regs,
                nets: nets,
                memories: memories,
                write_ports: write_ports,
                sync_read_ports: sync_read_ports,
                processes: processes,
                instances: instances,
                output_ports: output_ports,
                diagnostics: diagnostics,
                line_no: idx + 1,
                strict: strict
              )
              body_depth += brace_delta(lines, idx, 1)
              idx += 1
            end

            if body_depth.positive?
              diagnostics << Diagnostic.new(
                severity: :error,
                message: "Unterminated hw.module @#{mod_name}",
                line: idx + 1,
                column: 1,
                op: 'hw.module'
              )
            end
            module_spans[mod_name] = {
              start_line: module_start_line,
              end_line: idx
            }

            lower_large_array_writes(processes, value_map, regs, memories, write_ports) unless array_meta.empty?
            if resolve_forward_refs && Thread.current[:rhdl_circt_import_forward_refs_seen]
              resolution_state = {
                declared_names: declared_signal_names(input_ports, output_ports, nets, regs, memories),
                memory_names: Array(memories).map { |memory| memory.name.to_s }.to_set,
                signal_memo: {},
                expr_memo: {}
              }

              assigns = resolve_forward_refs_in_assigns(
                assigns,
                value_map: value_map,
                **resolution_state
              )
              processes = resolve_forward_refs_in_processes(
                processes,
                value_map: value_map,
                **resolution_state
              )
              write_ports = resolve_forward_refs_in_write_ports(
                write_ports,
                value_map: value_map,
                **resolution_state
              )
              sync_read_ports = resolve_forward_refs_in_sync_read_ports(
                sync_read_ports,
                value_map: value_map,
                **resolution_state
              )
              assigns = prune_literal_assigns_for_clocked_targets(assigns, processes)
              instances = resolve_forward_refs_in_instances(
                instances,
                value_map: value_map,
                **resolution_state
              )
            end

            # A reference can legally precede its definition in an HW graph.
            # Resolve the whole module before reporting absent SSA operands.
            if strict
              forward_refs.each_key do |token|
                next if value_map.key?(token)
                # Resultful LLHD blocks can lower directly into assignments.
                # Their SSA tuple is declared even when it leaves no scalar entry.
                base, index = token.split('#', 2)
                count = process_results[base]
                next if count && (index ? index.match?(/\A\d+\z/) && index.to_i < count : count == 1)

                diagnostics << Diagnostic.new(
                  severity: :error, message: "Unresolved operand #{token.inspect} in @#{mod_name}",
                  line: module_start_line, column: 1, op: 'hw.module'
                )
              end
            end

            unless initial_drives.empty?
              apply_llhd_initial_drives!(initial_drives, regs, memories, assigns, processes, diagnostics)
            end
            modules << IR::ModuleOp.new(
              name: mod_name,
              ports: input_ports + output_ports,
              nets: nets,
              regs: regs,
              assigns: assigns,
              processes: processes,
              instances: instances,
              memories: memories,
              write_ports: write_ports,
              sync_read_ports: sync_read_ports,
              parameters: module_parameters
            )
          end

          enforce_dependency_closure(
            modules: modules,
            module_spans: module_spans,
            diagnostics: diagnostics,
            strict: strict,
            top: top,
            extern_modules: extern_modules
          )

          modules = normalize_instance_port_connections(modules)
          unless llhd_only_import?
            modules = recover_memory_like_registers(modules)
            modules = recover_packed_shadow_memory_aliases(modules)
          end

          ImportResult.new(
            modules: modules,
            diagnostics: diagnostics,
            module_spans: module_spans,
            op_census: census,
            module_diagnostics: build_module_diagnostics(
              modules: modules,
              diagnostics: diagnostics,
              module_spans: module_spans
            )
          )
        ensure
          Thread.current[:rhdl_circt_import_array_elements_cache] = previous_array_elements_cache
          Thread.current[:rhdl_circt_import_literal_cache] = previous_literal_cache
          Thread.current[:rhdl_circt_import_signal_cache] = previous_signal_cache
          Thread.current[:rhdl_circt_import_expr_signature_cache] = previous_expr_signature_cache
          Thread.current[:rhdl_circt_import_expr_signature_active] = previous_expr_signature_active
          Thread.current[:rhdl_circt_import_simplify_expr_cache] = previous_simplify_expr_cache
          Thread.current[:rhdl_circt_import_simplify_expr_active] = previous_simplify_expr_active
          Thread.current[:rhdl_circt_import_expr_equivalent_cache] = previous_expr_equivalent_cache
          Thread.current[:rhdl_circt_import_llhd_block_state_tokens] = previous_llhd_block_state_tokens
          Thread.current[:rhdl_circt_import_forward_refs_seen] = previous_forward_refs_seen
          Thread.current[:rhdl_circt_unresolved] = previous_unresolved
          Thread.current[:rhdl_circt_import_llhd_only] = previous_llhd_only
        end

        def reset_module_scoped_import_caches!
          # These caches key off Ruby object identity. Keeping them alive across the
          # entire package import lets later modules observe stale results when large
          # imports reuse object ids. Scope them to one module/rewrite pass at a time.
          Thread.current[:rhdl_circt_import_array_elements_cache] = {}
          Thread.current[:rhdl_circt_import_expr_signature_cache] = {}
          Thread.current[:rhdl_circt_import_expr_signature_active] = {}
          Thread.current[:rhdl_circt_import_simplify_expr_cache] = {}
          Thread.current[:rhdl_circt_import_simplify_expr_active] = {}
          Thread.current[:rhdl_circt_import_expr_equivalent_cache] = {}
          Thread.current[:rhdl_circt_import_llhd_block_state_tokens] = {}
        end

        def op_census(text)
          counts = Hash.new(0)
          text.to_s.lines.each do |line|
            stripped = line.strip
            next if stripped.empty? || stripped.start_with?('//')

            match = stripped.match(/\A(?:%[^\s]+\s*=\s*)?([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+)\b/)
            next unless match

            counts[match[1]] += 1
          end
          counts
        end

        def brace_delta(lines, start_idx, consumed)
          Array(lines[start_idx, consumed]).sum { |line| line.count('{') - line.count('}') }
        end

        def parse_module_header(lines, start_idx, diagnostics)
          first = lines[start_idx]
          return nil unless first&.lstrip&.match?(/\Ahw\.module\b/)

          header_lines = []
          idx = start_idx
          found_body_open = false
          attribute_depth = 0
          paren_depth = 0

          while idx < lines.length
            line = lines[idx].strip
            header_lines << line
            body_open, attribute_depth, paren_depth = scan_line_for_module_body_open(line, attribute_depth, paren_depth)
            if body_open
              found_body_open = true
              break
            end
            idx += 1
          end

          unless found_body_open
            diagnostics << Diagnostic.new(
              severity: :error,
              message: 'Unterminated hw.module header',
              line: start_idx + 1,
              column: 1,
              op: 'hw.module'
            )
            return { valid: false, next_idx: lines.length }
          end

          header = header_lines.join(' ').gsub(/\s+/, ' ').strip
          header = strip_module_attributes(header)
          match = header.match(/\Ahw\.module(?:\s+private)?\s+@(?<name>[A-Za-z0-9_$.]+)(?:<(?<params>.*?)>)?\s*\((?<inputs>.*?)\)\s*(?:->\s*\((?<outputs>.*?)\))?\s*\{\s*\z/)
          unless match
            diagnostics << Diagnostic.new(
              severity: :error,
              message: "Invalid hw.module header syntax: #{header}",
              line: start_idx + 1,
              column: 1,
              op: 'hw.module'
            )
            return { valid: false, next_idx: idx + 1 }
          end

          {
            valid: true,
            name: match[:name],
            params: match[:params],
            inputs: match[:inputs],
            outputs: match[:outputs],
            directional_ports: match[:outputs].nil? && directional_port_list?(match[:inputs]),
            line_no: start_idx + 1,
            next_idx: idx + 1
          }
        end

        def directional_port_list?(raw)
          split_top_level_csv(raw).any? { |entry| entry.strip.match?(/\A(?:in|out)\b/) }
        end

        def seed_value_map(input_ports)
          input_ports.each_with_object({}) do |port, map|
            map["%#{port.name}"] = import_signal(name: port.name.to_s, width: port.width.to_i)
          end
        end

        def llhd_only_import?
          Thread.current[:rhdl_circt_import_llhd_only] == true
        end

        def strip_module_attributes(header)
          text = header.to_s
          out = +''
          idx = 0

          while idx < text.length
            if (skip_to = consume_attributes_block(text, idx))
              idx = skip_to
              next
            end

            out << text[idx]
            idx += 1
          end

          out.gsub(/\s+/, ' ').strip
        end

        def consume_attributes_block(text, idx)
          keyword = 'attributes'
          return nil unless text[idx, keyword.length] == keyword

          prev = idx.zero? ? nil : text[idx - 1]
          return nil if prev&.match?(/[A-Za-z0-9_]/)

          j = idx + keyword.length
          j += 1 while j < text.length && text[j].match?(/\s/)
          return nil unless j < text.length && text[j] == '{'

          depth = 0
          in_quote = false
          escaped = false

          while j < text.length
            ch = text[j]
            if in_quote
              if escaped
                escaped = false
              elsif ch == '\\'
                escaped = true
              elsif ch == '"'
                in_quote = false
              end
              j += 1
              next
            end

            case ch
            when '"'
              in_quote = true
            when '{'
              depth += 1
            when '}'
              depth -= 1
              return (j + 1) if depth.zero?
            end

            j += 1
          end

          text.length
        end

        def scan_line_for_module_body_open(line, attribute_depth, paren_depth)
          i = 0
          in_quote = false
          escaped = false

          while i < line.length
            ch = line[i]

            if in_quote
              if escaped
                escaped = false
              elsif ch == '\\'
                escaped = true
              elsif ch == '"'
                in_quote = false
              end
              i += 1
              next
            end

            if attribute_depth.positive?
              in_quote = true if ch == '"'
              attribute_depth += 1 if ch == '{'
              attribute_depth -= 1 if ch == '}'
              i += 1
              next
            end

            if ch == '"'
              in_quote = true
              i += 1
              next
            end

            if paren_depth.zero? && (m = line[i..].match(/\Aattributes\s*\{/))
              attribute_depth = 1
              i += m[0].length
              next
            end

            if ch == '('
              paren_depth += 1
              i += 1
              next
            end

            if ch == ')'
              paren_depth = [paren_depth - 1, 0].max
              i += 1
              next
            end

            if ch == '{'
              return [true, attribute_depth, paren_depth] if paren_depth.zero?
              i += 1
              next
            end

            i += 1
          end

          [false, attribute_depth, paren_depth]
        end

        def collect_multiline_instance(lines, start_idx)
          collect_multiline_until(
            lines,
            start_idx,
            complete: ->(text, balance) { text.include?('->') && balance <= 0 }
          )
        end

        def collect_multiline_output(lines, start_idx)
          collect_multiline_until(
            lines,
            start_idx,
            complete: ->(text, _balance) { text.include?(':') }
          )
        end

        def collect_multiline_until(lines, start_idx, complete:)
          text = ''
          idx = start_idx
          balance = 0

          while idx < lines.length
            part = lines[idx].strip
            break if idx > start_idx && part == '}'

            text = text.empty? ? part : "#{text} #{part}"
            balance += part.count('(') - part.count(')')
            return [text, (idx - start_idx + 1)] if complete.call(text, balance)
            idx += 1
          end

          consumed = [idx - start_idx, 1].max
          [text, consumed]
        end

        def collect_braced_block(lines, start_idx)
          collected = []
          idx = start_idx
          depth = 0

          while idx < lines.length
            raw = lines[idx].to_s
            collected << raw
            depth += raw.count('{')
            depth -= raw.count('}')
            idx += 1
            break if depth <= 0 && !collected.empty?
          end

          [collected, [idx - start_idx, 1].max]
        end

        def llhd_process_opener?(line)
          line.to_s.strip.match?(/\A(?:#{SSA_TOKEN_PATTERN}(?::\d+)?\s*=\s*)?llhd\.(?:process|combinational)(?:\s*->\s*.+)?\s*\{\z/o)
        end

        def parse_resultful_llhd_process_header(line)
          match = line.to_s.strip.match(/\A(#{SSA_TOKEN_PATTERN})(?::(\d+))?\s*=\s*llhd\.process\s*->\s*.+\{\z/o)
          return nil unless match

          { token: match[1], count: (match[2] || 1).to_i }
        end

        def collect_resultful_llhd_drive_lines(lines, start_idx:, process_token:)
          collected = []
          idx = start_idx

          while idx < lines.length
            line = normalize_body_line(lines[idx].to_s)
            if line.empty?
              idx += 1
              next
            end

            parsed = parse_llhd_drive(line)
            break unless parsed

            collected << line
            idx += 1
          end

          [collected, idx - start_idx]
        end

        def parse_llhd_process_block(process_lines, value_map:, array_meta:, array_element_refs:, assigns:, regs:, nets:,
                                     processes:, input_ports:,
                                     output_ports:, diagnostics:, line_no:, strict:)
          return true if one_shot_llhd_init_process?(process_lines)

          blocks, entry_target = parse_llhd_blocks(process_lines)
          return false if blocks.empty? || entry_target.nil?

          wait_block = blocks[entry_target]
          return false unless wait_block
          seeded_entry_map = seed_llhd_entry_block_args(value_map: value_map.dup, entry_block: wait_block)

          wait_term = parse_llhd_wait(wait_block[:terminator])
          return false unless wait_term

          check_block = blocks[wait_term[:target]]
          return false unless check_block

          edge_term = parse_cf_cond_br(check_block[:terminator])
          return false unless edge_term
          return false unless edge_term[:false_target] == entry_target
          return false if edge_term[:true_target] == entry_target

          clock_name = infer_llhd_clock_signal(
            wait_term: wait_term,
            wait_block: wait_block,
            check_block: check_block,
            value_map: seeded_entry_map
          )
          return false unless clock_name

          seq_statements = lower_llhd_clocked_process_statements(
            blocks: blocks,
            start_label: edge_term[:true_target],
            stop_label: entry_target,
            value_map: seeded_entry_map,
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict
          )
          return false if seq_statements.empty?
          seq_statements = simplify_seq_statements(seq_statements) unless llhd_only_import?

          reset_info =
            unless llhd_only_import?
              infer_llhd_process_reset(
                wait_term: wait_term,
                check_block: check_block,
                value_map: seeded_entry_map,
                clock_name: clock_name
              )
            end

          target_widths = {}
          collect_seq_targets(seq_statements).each do |target_name, expr|
            width = process_signal_width(
              target: target_name,
              expr: expr,
              input_ports: input_ports,
              output_ports: output_ports,
              nets: nets,
              regs: regs
            )
            target_widths[target_name] = [target_widths[target_name].to_i, width].max
          end

          target_widths.each do |target, width|
            next if process_target_declared?(target, input_ports: input_ports, output_ports: output_ports, regs: regs)

            regs << IR::Reg.new(name: target, width: width)
          end

          processes << IR::Process.new(
            name: :"llhd_proc_#{processes.length}",
            statements: seq_statements,
            clocked: true,
            clock: llhd_edge_clock(clock_name, wait_term, check_block, assigns, nets, input_ports + output_ports, regs),
            sensitivity_list: [],
            reset: reset_info&.fetch(:name, nil),
            reset_active_low: reset_info&.fetch(:active_low, false) || false,
            reset_values: llhd_reset_values(seq_statements, reset_info)
          )
          true
        rescue StandardError => e
          raise if e.is_a?(Timeout::Error)

          diagnostics << Diagnostic.new(
            severity: strict ? :error : :warning,
            message: "Failed parsing llhd.process at line #{line_no}: #{e.class}: #{e.message}",
            line: line_no,
            column: 1,
            op: 'llhd.process'
          )
          false
        end

        def parse_resultful_llhd_process_block(process_token:, process_lines:, drive_lines:, value_map:, array_meta:,
                                               signal_seeds:, initial_drives:,
                                               array_element_refs:, assigns:, regs:, nets:, memories:, write_ports:,
                                               sync_read_ports:, processes:, instances:, input_ports:, output_ports:,
                                               diagnostics:, line_no:, strict:)
          drive_lines = Array(drive_lines)
          return false if drive_lines.empty?

          blocks, entry_target = parse_llhd_blocks(process_lines)
          return false if blocks.empty? || entry_target.nil?

          wait_block = blocks[entry_target]
          return false unless wait_block
          seeded_entry_map = seed_llhd_entry_block_args(value_map: value_map.dup, entry_block: wait_block)

          wait_term = parse_llhd_wait(wait_block[:terminator])
          result_drive_lines, passthrough_drive_lines = drive_lines.partition do |line|
            drive = parse_llhd_drive(line)
            # A one-shot process can return just the enable of a constant drive.
            drive[:process_token] == process_token ||
              (!wait_term && drive[:enable_token]&.partition('#')&.first == process_token)
          end
          return false if result_drive_lines.empty?

          unless wait_term
            return false if blocks.any? { |_, block| parse_llhd_wait(block[:terminator]) }
            return false unless blocks.any? { |_, block| parse_llhd_halt(block[:terminator]) }

            collect_llhd_initial_drives!(
              process_token: process_token, drive_lines: result_drive_lines, initial_drives: initial_drives,
              blocks: blocks, entry_target: entry_target, value_map: seeded_entry_map, signal_seeds: signal_seeds,
              array_meta: array_meta, array_element_refs: array_element_refs, diagnostics: diagnostics,
              line_no: line_no, strict: strict
            )

            passthrough_drive_lines.each do |line|
              parse_body_line(
                line,
                value_map: value_map,
                array_meta: array_meta,
                array_element_refs: array_element_refs,
                assigns: assigns,
                regs: regs,
                nets: nets,
                memories: memories,
                write_ports: write_ports,
                sync_read_ports: sync_read_ports,
                processes: processes,
                instances: instances,
                output_ports: output_ports,
                diagnostics: diagnostics,
                line_no: line_no,
                strict: strict
              )
            end
            return true
          end

          check_block = blocks[wait_term[:target]]
          return false unless check_block

          seeded_check_map = apply_llhd_block_args(
            value_map: seeded_entry_map,
            target_block: check_block,
            branch_args: wait_term[:target_args]
          )

          edge_term = parse_cf_cond_br(check_block[:terminator])
          clock_name =
            if edge_term && edge_term[:false_target] == entry_target && edge_term[:true_target] != entry_target
              infer_llhd_clock_signal(
                wait_term: wait_term,
                wait_block: wait_block,
                check_block: check_block,
                value_map: seeded_entry_map
              )
            end

          stop_env_start_label =
            if clock_name && edge_term
              edge_term[:true_target]
            else
              wait_term[:target]
            end
          stop_env_start_map =
            if clock_name && edge_term
              apply_llhd_block_args(
                value_map: seeded_check_map,
                target_block: blocks[edge_term[:true_target]],
                branch_args: edge_term[:true_args]
              )
            else
              seeded_check_map
            end

          stop_env = resolve_llhd_stop_env(
            blocks: blocks,
            current_label: stop_env_start_label,
            stop_label: entry_target,
            stop_block: wait_block,
            value_map: stop_env_start_map,
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict,
            stack: []
          )
          return false if stop_env.empty?

          if clock_name
            seq_statements = build_resultful_llhd_drive_statements(
              process_token: process_token,
              drive_lines: result_drive_lines,
              stop_block: wait_block,
              stop_env: stop_env,
              yield_tokens: wait_term[:yield_tokens],
              value_map: seeded_entry_map,
              diagnostics: diagnostics,
              line_no: line_no,
              strict: strict
            )
            return false if seq_statements.empty?
            seq_statements = simplify_seq_statements(seq_statements) unless llhd_only_import?

            reset_info =
              unless llhd_only_import?
                infer_llhd_process_reset(
                  wait_term: wait_term,
                  check_block: check_block,
                  value_map: seeded_entry_map,
                  clock_name: clock_name
                )
              end

            target_widths = {}
            collect_seq_targets(seq_statements).each do |target_name, expr|
              width = process_signal_width(
                target: target_name,
                expr: expr,
                input_ports: input_ports,
                output_ports: output_ports,
                nets: nets,
                regs: regs
              )
              target_widths[target_name] = [target_widths[target_name].to_i, width].max
            end

            target_widths.each do |target, width|
              next if process_target_declared?(target, input_ports: input_ports, output_ports: output_ports, regs: regs)

              regs << IR::Reg.new(name: target, width: width)
            end

            processes << IR::Process.new(
              name: :"llhd_proc_#{processes.length}",
              statements: seq_statements,
              clocked: true,
              clock: llhd_edge_clock(clock_name, wait_term, check_block, assigns, nets, input_ports + output_ports, regs),
              sensitivity_list: [],
              reset: reset_info&.fetch(:name, nil),
              reset_active_low: reset_info&.fetch(:active_low, false) || false,
              reset_values: llhd_reset_values(seq_statements, reset_info)
            )
            passthrough_drive_lines.each do |line|
              parse_body_line(
                line,
                value_map: value_map,
                array_meta: array_meta,
                array_element_refs: array_element_refs,
                assigns: assigns,
                regs: regs,
                nets: nets,
                memories: memories,
                write_ports: write_ports,
                sync_read_ports: sync_read_ports,
                processes: processes,
                instances: instances,
                output_ports: output_ports,
                diagnostics: diagnostics,
                line_no: line_no,
                strict: strict
              )
            end
            return true
          end

          result_assigns = build_resultful_llhd_assigns(
            process_token: process_token,
            drive_lines: result_drive_lines,
            stop_block: wait_block,
            stop_env: stop_env,
            yield_tokens: wait_term[:yield_tokens],
            value_map: value_map,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict
          )
          return false if result_assigns.empty?

          assigns.concat(result_assigns)
          passthrough_drive_lines.each do |line|
            parse_body_line(
              line,
              value_map: value_map,
              array_meta: array_meta,
              array_element_refs: array_element_refs,
              assigns: assigns,
              regs: regs,
              nets: nets,
              memories: memories,
              write_ports: write_ports,
              sync_read_ports: sync_read_ports,
              processes: processes,
              instances: instances,
              output_ports: output_ports,
              diagnostics: diagnostics,
              line_no: line_no,
              strict: strict
            )
          end
          true
        rescue StandardError => e
          raise if e.is_a?(Timeout::Error)

          diagnostics << Diagnostic.new(
            severity: strict ? :error : :warning,
            message: "Failed parsing llhd.process results at line #{line_no}: #{e.class}: #{e.message}",
            line: line_no,
            column: 1,
            op: 'llhd.process'
          )
          false
        end

        # A one-shot process has no wait edge. Evaluate its bounded control
        # flow once, using the initial samples of llhd.sig, including arrays.
        def collect_llhd_initial_drives!(process_token:, drive_lines:, initial_drives:, blocks:, entry_target:,
                                         value_map:, signal_seeds:, array_meta:, array_element_refs:, diagnostics:,
                                         line_no:, strict:)
          inputs = value_map.transform_values do |value|
            if value.is_a?(IR::Signal) || value.is_a?(ArrayForwardRef)
              signal_seeds.fetch(value.name.to_s, value)
            else
              value
            end
          end
          results = resolve_llhd_stop_env(
            blocks: blocks, current_label: entry_target, stop_label: nil, stop_block: nil,
            value_map: inputs, array_meta: array_meta, array_element_refs: array_element_refs,
            diagnostics: diagnostics, line_no: line_no, strict: strict, stack: []
          )
          operand = lambda do |token|
            base, _, index = token.partition('#')
            base == process_token ? results[index.to_i] : inputs[token]
          end
          drive_lines.each do |line|
            drive = parse_llhd_drive(line)
            enable = drive[:enable_token] && operand.call(drive[:enable_token])
            next if literal_zero?(enable)

            if drive[:enable_token] && enable.nil?
              diagnostics << Diagnostic.new(severity: :error, line: line_no, column: 1, op: 'llhd.process',
                                            message: 'Unresolved LLHD initial drive enable')
              next
            end
            value = operand.call(drive[:value_token])
            value = simplify_expr(pack_array_value(value), assume_mux_condition_truth: false) if value.is_a?(ArrayValue)
            target = value_map[drive[:target_token]]
            conditional = enable && !literal_one?(enable)
            valid_value = conditional ? value.is_a?(IR::Expr) : value.is_a?(IR::Literal)
            if (target.is_a?(IR::Signal) || target.is_a?(ArrayForwardRef)) && valid_value
              initial_drives << InitialDrive.new(name: target.name.to_s, value: value, enable: enable, line: line_no)
            else
              diagnostics << Diagnostic.new(severity: :error, line: line_no, column: 1, op: 'llhd.process',
                                            message: "Nonconstant LLHD initial drive for #{drive[:target_token]}")
            end
          end
        end

        def unpack_initial_words(packed, depth, width)
          return [] if packed.nil?

          mask = (1 << width) - 1
          Array.new(depth) { |i| (packed >> (i * width)) & mask }
        end

        # firtool emits "initial if (rst) q = clear" alongside a flip-flop
        # with the same asynchronous reset. That drive is already modeled by
        # the register. Treating it as an unconditional preset changes power-on.
        def redundant_async_reset_drive?(drive, name, processes)
          signal = drive.enable
          active_low = false
          if signal.is_a?(IR::BinaryOp)
            signal = signal.inverted_bit_signal
            active_low = true
          end
          return false unless signal.is_a?(IR::Signal)

          # For an all-ones reset CIRCT can drive a replicated enable.
          # Only the value on the asserted branch reaches the flip-flop.
          reset = { name: signal.name.to_s, active_low: active_low }
          asserted = llhd_reset_literal(drive.value, reset, {}.compare_by_identity)
          return false unless asserted

          processes.any? do |process|
            process.reset_kind == :async && process.reset.to_s == reset[:name] &&
              process.reset_active_low == active_low && process.reset_values[name] == asserted.value
          end
        end

        def apply_llhd_initial_drives!(drives, regs, memories, assigns, processes, diagnostics)
          # An LLHD wire and its storage can have different SSA names.
          # Wait for all drivers, including later seq.firreg operations.
          names = (regs + memories).map { |reg| reg.name.to_s }.to_set
          storage = {}
          assigns.each do |assign|
            next unless assign.expr.is_a?(IR::Signal) && names.include?(assign.expr.name.to_s)

            storage[assign.target.to_s] = assign.expr.name.to_s
          end
          initial_drives = {}
          drives.each do |drive|
            name = names.include?(drive.name) ? drive.name : storage.fetch(drive.name, drive.name)
            if drive.enable.nil? || literal_one?(drive.enable)
              initial_drives[name] = drive.value
            elsif !redundant_async_reset_drive?(drive, name, processes)
              diagnostics << Diagnostic.new(severity: :error, line: drive.line, column: 1, op: 'llhd.process',
                                            message: "Nonconstant LLHD initial drive enable for #{drive.name}")
            end
          end
          regs.map! do |reg|
            initial = initial_drives.delete(reg.name.to_s)
            next reg unless initial

            IR::Reg.new(name: reg.name, width: reg.width, reset_value: reg.reset_value, initial_value: initial.value)
          end
          memories.map! do |memory|
            initial = initial_drives.delete(memory.name.to_s)
            next memory unless initial

            IR::Memory.new(name: memory.name, depth: memory.depth, width: memory.width,
                           initial_data: unpack_initial_words(initial.value, memory.depth, memory.width))
          end
          initial_drives.each do |name, value|
            assigns << IR::Assign.new(target: name, expr: value)
          end
        end

        # Imported vendor-memory helpers can legitimately unroll long resultful LLHD
        # loops (for example 128-entry clear passes) before they yield back to the
        # stop block. Keep the cap high enough to lower those models without falling
        # back into the generic parser.
        LLHD_STOP_ENV_MAX_CALLS = 5000
        LLHD_LOOP_SUMMARY_VISITS = 1024

        def resolve_llhd_stop_env(blocks:, current_label:, stop_label:, stop_block:, value_map:, array_meta:,
                                  array_element_refs:, diagnostics:, line_no:, strict:, stack:,
                                  call_counter: nil)
          # Follow deterministic edges iteratively. A reset loop can visit
          # thousands of blocks before yielding, even with no symbolic forks.
          call_counter ||= [0]
          visited = Set.new(stack)
          loop do
            block = blocks[current_label]
            return {} unless block

            call_counter[0] += 1
            return {} if call_counter[0] > LLHD_STOP_ENV_MAX_CALLS
            local_map = value_map.dup

            Array(block[:instructions]).each do |instruction|
              parse_non_drive_process_instruction(
                instruction,
                value_map: local_map,
                array_meta: array_meta,
                array_element_refs: array_element_refs,
                diagnostics: diagnostics,
                line_no: line_no,
                strict: strict
              )
            end

            state_key = llhd_block_state_key(current_label: current_label, block: block, value_map: local_map)
            return {} unless visited.add?(state_key)

            terminator = block[:terminator].to_s.strip
            if (halt = parse_llhd_halt(terminator))
              return {} unless stop_label.nil?

              return halt[:result_tokens].each_with_index.to_h do |token, index|
                [index, simplify_value(local_map[token], assume_mux_condition_truth: false)]
              end
            end
            return {} if terminator == 'llhd.yield'

            if (cond_br = parse_cf_cond_br(terminator))
              cond_expr = simplify_expr(lookup_value(local_map, cond_br[:cond_token], width: 1))
              unless cond_expr.is_a?(IR::Literal)
                # A conditional update inside a loop usually jumps straight
                # back to the other arm's destination. Merge the SSA block
                # arguments there, before evaluating the shared continuation.
                # Otherwise every symbolic update doubles the remaining paths.
                join = llhd_branch_join(blocks, cond_br, stop_label)
                destination = join || stop_label
                envs = %i[true false].map do |arm|
                  resolve_llhd_branch_stop_env(
                    blocks: blocks,
                    target_label: cond_br.fetch(:"#{arm}_target"),
                    branch_args: cond_br.fetch(:"#{arm}_args"),
                    stop_label: destination,
                    stop_block: join ? blocks.fetch(join) : stop_block,
                    local_map: local_map,
                    array_meta: array_meta,
                    array_element_refs: array_element_refs,
                    diagnostics: diagnostics,
                    line_no: line_no,
                    strict: strict,
                    stack: visited,
                    call_counter: call_counter
                  )
                end
                merged = merge_expr_envs(cond_expr, *envs)
                return merged unless join

                current_label = join
                value_map = local_map.merge(merged)
                next
              end
              target_label, branch_args =
                if cond_expr.value.to_i.zero?
                  [cond_br[:false_target], cond_br[:false_args]]
                else
                  [cond_br[:true_target], cond_br[:true_args]]
                end
            elsif (br = parse_cf_br(terminator))
              target_label = br[:target]
              branch_args = br[:args]
            else
              return {}
            end

            if target_label == stop_label
              return stop_env_from_branch_args(value_map: local_map, stop_block: stop_block, branch_args: branch_args)
            end

            current_label = target_label
            value_map = apply_llhd_block_args(value_map: local_map, target_block: blocks[current_label], branch_args: branch_args)
          end
        end

        def llhd_branch_join(blocks, branch, stop_label)
          lhs = branch[:true_target]
          rhs = branch[:false_target]
          return if lhs == stop_label || rhs == stop_label

          return lhs if lhs == rhs

          # A diamond can have separate update blocks on both sides, and a
          # case ladder may nest more conditionals in one of those arms. A
          # join is safe only if every path reaches it before the wait block.
          [[lhs, rhs], [rhs, lhs]].each do |arm, other|
            target = parse_cf_br(blocks.dig(arm, :terminator))&.fetch(:target)
            next unless target && target != stop_label
            return target if llhd_all_paths_reach?(blocks, other, target, stop_label)
          end
          nil
        end

        def llhd_all_paths_reach?(blocks, label, target, stop_label, memo = {})
          return true if label == target
          return false if label == stop_label
          return memo[label] if memo.key?(label)

          memo[label] = false # A back edge cannot prove convergence.
          terminator = blocks.dig(label, :terminator)
          memo[label] =
            if (br = parse_cf_br(terminator))
              llhd_all_paths_reach?(blocks, br[:target], target, stop_label, memo)
            elsif (cond = parse_cf_cond_br(terminator))
              llhd_all_paths_reach?(blocks, cond[:true_target], target, stop_label, memo) &&
                llhd_all_paths_reach?(blocks, cond[:false_target], target, stop_label, memo)
            else
              false
            end
        end

        def resolve_llhd_branch_stop_env(blocks:, target_label:, branch_args:, stop_label:, stop_block:, local_map:,
                                         array_meta:, array_element_refs:, diagnostics:, line_no:, strict:, stack:,
                                         call_counter: nil)
          if target_label == stop_label
            return stop_env_from_branch_args(
              value_map: local_map,
              stop_block: stop_block,
              branch_args: branch_args
            )
          end

          next_map = apply_llhd_block_args(
            value_map: local_map,
            target_block: blocks[target_label],
            branch_args: branch_args
          )
          resolve_llhd_stop_env(
            blocks: blocks,
            current_label: target_label,
            stop_label: stop_label,
            stop_block: stop_block,
            value_map: next_map,
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict,
            stack: stack,
            call_counter: call_counter
          )
        end

        def stop_env_from_branch_args(value_map:, stop_block:, branch_args:)
          mapped = apply_llhd_block_args(
            value_map: value_map,
            target_block: stop_block,
            branch_args: branch_args
          )

          Array(stop_block[:args]).each_with_object({}) do |arg_spec, env|
            env[arg_spec[:name]] = mapped[arg_spec[:name]]
          end
        end

        def merge_expr_envs(condition, true_env, false_env)
          condition = simplify_expr(condition, assume_mux_condition_truth: false)
          if condition.is_a?(IR::Literal)
            return condition.value.to_i.zero? ? false_env : true_env
          end

          keys = (Array(true_env).map(&:first) + Array(false_env).map(&:first)).uniq
          keys.each_with_object({}) do |key, merged|
            lhs = simplify_value(true_env[key], assume_mux_condition_truth: false)
            rhs = simplify_value(false_env[key], assume_mux_condition_truth: false)
            if expr_equivalent?(lhs, rhs)
              merged[key] = lhs || rhs
              next
            end

            next if lhs.nil? && rhs.nil?
            if lhs.nil?
              merged[key] = rhs
              next
            end
            if rhs.nil?
              merged[key] = lhs
              next
            end

            merged[key] = merge_array_branch_values(condition: condition, when_true: lhs, when_false: rhs)
            next if merged[key]

            width = [lhs&.width.to_i, rhs&.width.to_i, 1].max
            merged[key] = IR::Mux.new(
              condition: condition,
              when_true: ensure_expr_with_width(lhs, width: width),
              when_false: ensure_expr_with_width(rhs, width: width),
              width: width
            )
          end
        end

        def merge_array_branch_values(condition:, when_true:, when_false:)
          array_type = array_type_for_value(when_true) || array_type_for_value(when_false)
          return nil unless array_type

          if array_type[:len] > IR::MAX_REGISTER_ARRAY_DEPTH
            write, other = when_false.is_a?(ArrayWriteCandidate) ? [when_false, when_true] : [when_true, when_false]
            if write.is_a?(ArrayWriteCandidate) && other.is_a?(ArrayValue) &&
               other.elements.all? { |element| literal_zero_expr?(element, width: other.element_width) }
              clear = write.equal?(when_false) ? condition : invert_boolean_expr(condition)
              cleared = write.dup
              cleared.clear_expr = write.clear_expr ? combine_boolean_exprs(clear, write.clear_expr, op: :|) : clear
              return cleared
            end
          end

          # A conditional update to the same word needs a data mux, not a
          # separate array-wide mux for every byte-enable branch.
          if when_true.is_a?(ArrayWriteCandidate) && when_false.is_a?(ArrayWriteCandidate) &&
             when_true.base_token == when_false.base_token &&
             when_true.hold_token == when_false.hold_token &&
             expr_equivalent?(when_true.index_expr, when_false.index_expr) &&
             expr_equivalent?(when_true.enable_expr, when_false.enable_expr) &&
             expr_equivalent?(when_true.clear_expr, when_false.clear_expr)
            merged = when_true.dup
            merged.new_element = IR::Mux.new(
              condition: condition, when_true: when_true.new_element, when_false: when_false.new_element,
              width: array_type[:element_width]
            )
            return merged
          end

          if when_true.is_a?(ArrayWriteCandidate) &&
             array_base_matches?(
               when_false,
               base_token: when_true.base_token,
               base_name: when_true.base_name,
               total_width: array_type[:total_width]
             )
            return gate_array_write(when_true, condition)
          end

          if when_false.is_a?(ArrayWriteCandidate) &&
             array_base_matches?(
               when_true,
               base_token: when_false.base_token,
               base_name: when_false.base_name,
               total_width: array_type[:total_width]
             )
            return gate_array_write(when_false, invert_boolean_expr(condition))
          end

          true_elements = array_elements_from_value(
            when_true,
            length: array_type[:len],
            element_width: array_type[:element_width]
          )
          false_elements = array_elements_from_value(
            when_false,
            length: array_type[:len],
            element_width: array_type[:element_width]
          )

          merged_elements = true_elements.zip(false_elements).map do |lhs, rhs|
            lhs = simplify_expr(lhs, assume_mux_condition_truth: false)
            rhs = simplify_expr(rhs, assume_mux_condition_truth: false)
            if expr_equivalent?(lhs, rhs)
              lhs
            else
              IR::Mux.new(
                condition: condition,
                when_true: lhs,
                when_false: rhs,
                width: array_type[:element_width]
              )
            end
          end

          ArrayValue.new(
            elements: merged_elements,
            length: array_type[:len],
            element_width: array_type[:element_width]
          )
        end

        def array_type_for_value(value)
          case value
          when ArrayValue
            { len: value.length.to_i, element_width: value.element_width.to_i, total_width: value.width.to_i }
          when ArrayWriteCandidate
            { len: value.length.to_i, element_width: value.element_width.to_i, total_width: value.width.to_i }
          when ArrayForwardRef
            { len: value.length.to_i, element_width: value.element_width.to_i, total_width: value.width.to_i }
          end
        end

        def gate_array_write(write, enable)
          gated = write.dup
          gated.enable_expr = merge_array_enable(enable, write.enable_expr)
          gated.clear_expr = merge_array_enable(enable, write.clear_expr) if write.clear_expr
          gated
        end

        def merge_array_enable(branch_condition, existing_enable)
          existing = existing_enable || import_literal(value: 1, width: 1)
          existing = ensure_expr_with_width(existing, width: 1)
          branch = ensure_expr_with_width(branch_condition, width: 1)
          return branch if existing.is_a?(IR::Literal) && existing.value.to_i == 1

          combine_boolean_exprs(branch, existing, op: :&)
        end

        def combine_boolean_exprs(lhs, rhs, op:)
          lhs = ensure_expr_with_width(lhs, width: 1)
          rhs = ensure_expr_with_width(rhs, width: 1)

          neutral = (op == :&) ? 1 : 0
          return rhs if lhs.is_a?(IR::Literal) && lhs.value.to_i == neutral
          return lhs if rhs.is_a?(IR::Literal) && rhs.value.to_i == neutral

          IR::BinaryOp.new(
            op: op,
            left: lhs,
            right: rhs,
            width: 1
          )
        end

        def fold_literal_binary_expr(left:, right:, op:, width:)
          return nil unless left.is_a?(IR::Literal) && right.is_a?(IR::Literal)

          lhs = left.value.to_i & ((1 << left.width) - 1)
          rhs = right.value.to_i & ((1 << right.width) - 1)
          value = case op
                  when *IR::BinaryOp::SIGNED_OPS
                    signed = RHDL::DSL::Signed.evaluate(op, lhs, rhs, left.width)
                    return nil if signed.nil?

                    signed
                  when :+ then lhs + rhs
                  when :- then lhs - rhs
                  when :* then lhs * rhs
                  when :/ then return nil if rhs.zero?
                               lhs / rhs
                  when :% then return nil if rhs.zero?
                               lhs % rhs
                  when :& then lhs & rhs
                  when :| then lhs | rhs
                  when :^ then lhs ^ rhs
                  when :'<<' then rhs >= width ? 0 : lhs << rhs
                  when :'>>' then lhs >> [rhs, left.width].min
                  when :== then lhs == rhs ? 1 : 0
                  when :'!=' then lhs != rhs ? 1 : 0
                  when :< then lhs < rhs ? 1 : 0
                  when :<= then lhs <= rhs ? 1 : 0
                  when :> then lhs > rhs ? 1 : 0
                  when :>= then lhs >= rhs ? 1 : 0
                  else
                    return nil
                  end

          IR::Literal.new(value: value & ((1 << width) - 1), width: width)
        end

        def build_resultful_llhd_drive_statements(process_token:, drive_lines:, stop_block:, stop_env:, yield_tokens:,
                                                  value_map:, diagnostics:, line_no:, strict:)
          result_token_map = resultful_llhd_result_token_map(
            process_token: process_token,
            stop_block: stop_block,
            yield_tokens: yield_tokens
          )

          Array(drive_lines).flat_map do |line|
            parsed_drive = parse_llhd_drive(line)
            next [] unless parsed_drive

            value_name = result_token_map[parsed_drive[:value_token]]
            enable_name = parsed_drive[:enable_token] ? result_token_map[parsed_drive[:enable_token]] : nil
            next [] unless value_name

            value_expr = stop_env.fetch(value_name) { value_map[value_name] }
            next [] if value_expr.nil?

            if value_expr.is_a?(ArrayWriteCandidate) && value_expr.length > IR::MAX_REGISTER_ARRAY_DEPTH &&
               value_map[parsed_drive[:target_token]].is_a?(ArrayForwardRef)
              enable = stop_env.fetch(enable_name) { value_map[enable_name] } if enable_name
              write = enable ? gate_array_write(value_expr, enable) : value_expr
              next [IR::SeqAssign.new(target: value_map[parsed_drive[:target_token]].name, expr: write)]
            end

            enable_expr =
              if enable_name
                stop_env.fetch(enable_name) { value_map[enable_name] } || IR::Literal.new(value: 0, width: 1)
              else
                IR::Literal.new(value: 1, width: 1)
              end

            build_llhd_drive_statements(
              parsed_drive: parsed_drive,
              value_map: value_map,
              value_expr: pack_array_value(value_expr),
              enable_expr: enable_expr
            )
          rescue StandardError => e
            raise if e.is_a?(Timeout::Error)

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Failed lowering llhd.drv result at line #{line_no}: #{e.class}: #{e.message}",
              line: line_no,
              column: 1,
              op: 'llhd.drv'
            )
            []
          end
        end

        def build_resultful_llhd_assigns(process_token:, drive_lines:, stop_block:, stop_env:, yield_tokens:,
                                         value_map:,
                                         diagnostics:, line_no:, strict:)
          result_token_map = resultful_llhd_result_token_map(
            process_token: process_token,
            stop_block: stop_block,
            yield_tokens: yield_tokens
          )

          Array(drive_lines).filter_map do |line|
            parsed_drive = parse_llhd_drive(line)
            next unless parsed_drive

            value_name = result_token_map[parsed_drive[:value_token]]
            enable_name = parsed_drive[:enable_token] ? result_token_map[parsed_drive[:enable_token]] : nil
            next unless value_name

            value_expr = stop_env.fetch(value_name) { value_map[value_name] }
            next if value_expr.nil?

            target_expr = lookup_value(value_map, parsed_drive[:target_token], width: parsed_drive[:width])
            target_name = if target_expr.is_a?(IR::Signal)
                            target_expr.name.to_s
                          else
                            parsed_drive[:target_token].to_s.delete_prefix('%')
                          end

            expr = ensure_expr_with_width(pack_array_value(value_expr), width: parsed_drive[:width])
            if enable_name
              enable_expr = ensure_expr_with_width(stop_env.fetch(enable_name) { value_map[enable_name] } || IR::Literal.new(value: 0, width: 1), width: 1)
              if enable_expr.is_a?(IR::Literal)
                next if enable_expr.value.to_i.zero?
              else
                expr = IR::Mux.new(
                  condition: enable_expr,
                  when_true: expr,
                  when_false: ensure_expr_with_width(target_expr, width: parsed_drive[:width]),
                  width: parsed_drive[:width]
                )
              end
            end

            IR::Assign.new(target: target_name, expr: expr)
          rescue StandardError => e
            raise if e.is_a?(Timeout::Error)

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Failed lowering llhd.drv result assign at line #{line_no}: #{e.class}: #{e.message}",
              line: line_no,
              column: 1,
              op: 'llhd.drv'
            )
            nil
          end
        end

        def resultful_llhd_result_token_map(process_token:, stop_block:, yield_tokens:)
          stop_arg_names = Array(stop_block[:args]).map { |arg_spec| arg_spec[:name] }
          yielded_names = Array(yield_tokens).map { |token| normalize_value_token(token) }

          # Explicit yields may reorder block arguments, omit values, or
          # interleave constants defined outside the process. A single such
          # constant must not shift the positions of all subsequent results.
          result_names = yielded_names.empty? ? stop_arg_names : yielded_names

          result_names.each_with_index.each_with_object({}) do |(name, idx), map|
            map["#{process_token}##{idx}"] = name
          end
        end

        def parse_llhd_combinational_block(process_lines, value_map:, array_meta:, array_element_refs:, assigns:, regs:,
                                           nets:, input_ports:, output_ports:,
                                           diagnostics:, line_no:, strict:)
          blocks, entry_target = parse_llhd_blocks(process_lines)
          return false if blocks.empty? || entry_target.nil?

          statements = build_llhd_statement_block(
            blocks: blocks,
            current_label: entry_target,
            stop_label: nil,
            value_map: seed_llhd_entry_block_args(value_map: value_map.dup, entry_block: blocks[entry_target]),
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict,
            stack: []
          )
          return false if statements.empty?

          env = evaluate_combinational_statements(statements)
          return true if env.empty?

          env.each do |target_name, expr|
            next if target_name.to_s.empty?
            next if expr.nil?
            next if expr.is_a?(IR::Signal) && expr.name.to_s == target_name.to_s

            width = process_signal_width(
              target: target_name,
              expr: expr,
              input_ports: input_ports,
              output_ports: output_ports,
              nets: nets,
              regs: regs
            )
            unless process_target_declared?(target_name, input_ports: input_ports, output_ports: output_ports, regs: regs) ||
                   nets.any? { |net| net.name.to_s == target_name.to_s }
              nets << IR::Net.new(name: target_name, width: width)
            end

            assigns << IR::Assign.new(target: target_name, expr: expr)
          end
          true
        rescue StandardError => e
          raise if e.is_a?(Timeout::Error)

          diagnostics << Diagnostic.new(
            severity: strict ? :error : :warning,
            message: "Failed parsing llhd.combinational at line #{line_no}: #{e.class}: #{e.message}",
            line: line_no,
            column: 1,
            op: 'llhd.combinational'
          )
          false
        end

        def parse_llhd_blocks(process_lines)
          lines = Array(process_lines).map { |line| normalize_body_line(line) }
          return [{}, nil] if lines.empty?
          return [{}, nil] unless llhd_process_opener?(lines.first)

          blocks = {}
          current_label = nil
          entry_target = nil

          lines[1...-1].each do |line|
            next if line.empty?

            if (label_match = line.match(/\A(\^bb\d+)(?:\(([^)]*)\))?:/))
              current_label = label_match[1]
              blocks[current_label] ||= {
                instructions: [],
                terminator: nil,
                args: [],
                entry_args: []
              }
              parsed_args = parse_block_arguments(label_match[2])
              blocks[current_label][:args] = parsed_args unless parsed_args.empty?
              next
            end

            if current_label.nil?
              br = parse_cf_br(line)
              if br
                entry_target = br[:target] if entry_target.nil?
                current_label = br[:target]
                blocks[current_label] ||= { instructions: [], terminator: nil, args: [], entry_args: [] }
                blocks[current_label][:entry_args] = br[:args] if Array(blocks[current_label][:entry_args]).empty?
                next
              end

              current_label = '^bb0'
              entry_target ||= current_label
              blocks[current_label] ||= { instructions: [], terminator: nil, args: [], entry_args: [] }
            end

            if parse_cf_cond_br(line) || parse_cf_br(line) || parse_llhd_wait(line) || line == 'llhd.yield' || parse_llhd_halt(line)
              blocks[current_label][:terminator] = line
            else
              blocks[current_label][:instructions] << line
            end
          end

          entry_target ||= blocks.keys.first
          [blocks, entry_target]
        end

        def parse_cf_br(line)
          m = line.to_s.strip.match(/\Acf\.br\s+(.+)\z/)
          return nil unless m

          target = parse_cf_target(m[1])
          return nil unless target

          {
            target: target[:label],
            args: target[:args]
          }
        end

        def parse_cf_cond_br(line)
          m = line.to_s.strip.match(/\Acf\.cond_br\s+(#{SSA_TOKEN_PATTERN})\s*,\s*(.+)\z/o)
          return nil unless m

          targets = split_top_level_csv(m[2])
          return nil unless targets.length == 2

          true_target = parse_cf_target(targets[0])
          false_target = parse_cf_target(targets[1])
          return nil unless true_target && false_target

          {
            cond_token: m[1],
            true_target: true_target[:label],
            true_args: true_target[:args],
            false_target: false_target[:label],
            false_args: false_target[:args]
          }
        end

        def parse_llhd_wait(line)
          yielded = line.to_s.strip.match(/\Allhd\.wait\s+yield\s+\((.+)\)\s*,\s*\((.+)\)\s*,\s*(\^bb\d+(?:\([^)]*\))?)\z/)
          if yielded
            target = parse_cf_target(yielded[3])
            return nil unless target

            value_tokens = split_top_level_csv(yielded[2].split(':', 2).first.to_s)
                             .map { |token| normalize_value_token(token) }
                             .reject(&:empty?)
            yield_tokens = split_top_level_csv(yielded[1].split(':', 2).first.to_s)
                             .map { |token| normalize_value_token(token) }
                             .reject(&:empty?)
            return {
              value_tokens: value_tokens,
              yield_tokens: yield_tokens,
              target: target[:label],
              target_args: target[:args]
            }
          end

          m = line.to_s.strip.match(/\Allhd\.wait\s+\((.+)\)\s*,\s*(\^bb\d+)\z/)
          return nil unless m

          value_tokens = split_top_level_csv(m[1].split(':', 2).first.to_s)
                           .map { |token| normalize_value_token(token) }
                           .reject(&:empty?)
          {
            value_tokens: value_tokens,
            yield_tokens: [],
            target: m[2],
            target_args: []
          }
        end

        def parse_llhd_halt(line)
          m = line.to_s.strip.match(/\Allhd\.halt(?:\s+(.+?)\s*:\s*(.+))?\z/)
          return nil unless m

          result_tokens =
            if m[1]
              split_top_level_csv(m[1]).map { |token| normalize_value_token(token) }.reject(&:empty?)
            else
              []
            end
          result_types =
            if m[2]
              split_top_level_csv(m[2]).map(&:strip).reject(&:empty?)
            else
              []
            end

          {
            result_tokens: result_tokens,
            result_types: result_types
          }
        end

        def infer_llhd_clock_signal(wait_term:, wait_block:, check_block:, value_map:)
          probe_token = wait_term[:value_tokens].first
          if probe_token
            probe_expr = lookup_value(value_map, probe_token, width: 1)
            return probe_expr.name.to_s if probe_expr.is_a?(IR::Signal)
          end

          [wait_block, check_block].each do |block|
            Array(block[:instructions]).each do |instruction|
              m = instruction.match(/\A#{SSA_TOKEN_PATTERN}\s*=\s*llhd\.prb\s+(#{SSA_TOKEN_PATTERN})\s*:\s*i1\z/o)
              next unless m

              signal_expr = lookup_value(value_map, m[1], width: 1)
              return signal_expr.name.to_s if signal_expr.is_a?(IR::Signal)
            end
          end

          nil
        end

        # circt-verilog detects a falling edge as previous & ~current,
        # and a rising edge as ~previous & current.
        def llhd_edge_kind(token, check_block)
          return unless token

          instructions = check_block[:instructions]
          inversion = instructions.find do |line|
            line.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*comb\.xor\s+(?:bin\s+)?#{Regexp.escape(token)}\s*,\s*%true\s*:\s*i1\z/)
          end
          edge_token = inversion ? inversion.split.first : token
          return unless instructions.any? do |line|
            line.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*comb\.and\s+(?:bin\s+)?#{SSA_TOKEN_PATTERN}\s*,\s*#{Regexp.escape(edge_token)}\s*:\s*i1\z/)
          end

          inversion ? :falling : :rising
        end

        def llhd_edge_clock(clock_name, wait_term, check_block, assigns, nets, ports, regs)
          return clock_name unless llhd_edge_kind(wait_term[:value_tokens].first, check_block) == :falling

          # Keep the actual sampled clock, including a divider or a gate.
          inverted = assigns.find do |assign|
            op = assign.expr
            op.is_a?(IR::UnaryOp) && op.op == :'~' && op.operand.is_a?(IR::Signal) &&
              op.operand.name.to_s == clock_name && op.width == 1
          end
          return inverted.target.to_s if inverted

          used = (nets + ports + regs).map { |signal| signal.name.to_s }.to_set
          name = "#{clock_name}_inverted"
          name = "#{name}_" while used.include?(name)
          nets << IR::Net.new(name: name, width: 1)
          signal = IR::Signal.new(name: clock_name, width: 1)
          assigns << IR::Assign.new(target: name, expr: IR::UnaryOp.new(op: :'~', operand: signal, width: 1))
          name
        end

        def lower_llhd_clocked_process_statements(blocks:, start_label:, stop_label:, value_map:, array_meta:,
                                                  array_element_refs:, diagnostics:, line_no:, strict:)
          build_llhd_statement_block(
            blocks: blocks,
            current_label: start_label,
            stop_label: stop_label,
            value_map: value_map.dup,
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict,
            stack: []
          )
        end

        def build_llhd_statement_block(blocks:, current_label:, stop_label:, value_map:, array_meta:, array_element_refs:,
                                       diagnostics:, line_no:, strict:, stack:)
          return [] if !stop_label.nil? && current_label == stop_label
          block = blocks[current_label]
          return [] unless block

          local_map = value_map.dup
          statements = []

          Array(block[:instructions]).each do |instruction|
            parsed_drive = parse_llhd_drive(instruction)
            if parsed_drive
              statements.concat(
                build_llhd_drive_statements(
                  parsed_drive: parsed_drive,
                  value_map: local_map,
                  array_element_refs: array_element_refs
                )
              )
              next
            end

            parse_non_drive_process_instruction(
              instruction,
              value_map: local_map,
              array_meta: array_meta,
              array_element_refs: array_element_refs,
              diagnostics: diagnostics,
              line_no: line_no,
              strict: strict
            )
          end

          state_key = llhd_block_state_key(current_label: current_label, block: block, value_map: local_map)
          return [] if stack.include?(state_key)

          next_stack = stack + [state_key]

          terminator = block[:terminator].to_s.strip
          return statements if terminator == 'llhd.yield' || parse_llhd_halt(terminator)

          if (cond_br = parse_cf_cond_br(terminator))
            cond_expr = lookup_value(local_map, cond_br[:cond_token], width: 1)
            true_map = apply_llhd_block_args(
              value_map: local_map,
              target_block: blocks[cond_br[:true_target]],
              branch_args: cond_br[:true_args]
            )
            false_map = apply_llhd_block_args(
              value_map: local_map,
              target_block: blocks[cond_br[:false_target]],
              branch_args: cond_br[:false_args]
            )
            then_statements = build_llhd_statement_block(
              blocks: blocks,
              current_label: cond_br[:true_target],
              stop_label: stop_label,
              value_map: true_map,
              array_meta: array_meta,
              array_element_refs: array_element_refs,
              diagnostics: diagnostics,
              line_no: line_no,
              strict: strict,
              stack: next_stack
            )
            else_statements = build_llhd_statement_block(
              blocks: blocks,
              current_label: cond_br[:false_target],
              stop_label: stop_label,
              value_map: false_map,
              array_meta: array_meta,
              array_element_refs: array_element_refs,
              diagnostics: diagnostics,
              line_no: line_no,
              strict: strict,
              stack: next_stack
            )
            statements << IR::If.new(
              condition: cond_expr,
              then_statements: then_statements,
              else_statements: else_statements
            )
            return statements
          end

          if (br = parse_cf_br(terminator))
            unless !stop_label.nil? && br[:target] == stop_label
              next_map = apply_llhd_block_args(
                value_map: local_map,
                target_block: blocks[br[:target]],
                branch_args: br[:args]
              )
              statements.concat(
                build_llhd_statement_block(
                  blocks: blocks,
                  current_label: br[:target],
                  stop_label: stop_label,
                  value_map: next_map,
                  array_meta: array_meta,
                  array_element_refs: array_element_refs,
                  diagnostics: diagnostics,
                  line_no: line_no,
                  strict: strict,
                  stack: next_stack
                )
              )
            end
            return statements
          end

          statements
        end

        def parse_block_arguments(raw_args)
          return [] if raw_args.nil? || raw_args.strip.empty?

          split_top_level_csv(raw_args).filter_map do |entry|
            token = entry.to_s.strip
            m = token.match(/\A(#{SSA_TOKEN_PATTERN})\s*:\s*(.+)\z/o)
            next unless m

            type = m[2].to_s.strip
            array_type = array_type_from_string(type)
            width =
              array_type&.dig(:total_width) ||
              integer_type_width(type) ||
              type.match(/!llhd\.ref<i(\d+)>/)&.captures&.first&.to_i ||
              type.match(/<i(\d+)>/)&.captures&.first&.to_i ||
              1

            { name: m[1], width: width, array_type: array_type }
          end
        end

        def parse_cf_target(target_text)
          m = target_text.to_s.strip.match(/\A(\^bb\d+)(?:\((.*)\))?\z/)
          return nil unless m

          args = if m[2]
                   raw_args = strip_trailing_branch_arg_types(m[2])
                   split_top_level_csv(raw_args).map do |entry|
                     normalize_value_token(entry.to_s.split(':', 2).first.to_s)
                   end
                 else
                   []
                 end
          { label: m[1], args: args }
        end

        def strip_trailing_branch_arg_types(raw_args)
          text = raw_args.to_s
          angle_depth = 0
          paren_depth = 0
          bracket_depth = 0
          brace_depth = 0
          in_quote = false
          escaped = false
          idx = 0

          while idx < text.length
            ch = text[idx]

            if in_quote
              if escaped
                escaped = false
              elsif ch == '\\'
                escaped = true
              elsif ch == '"'
                in_quote = false
              end
              idx += 1
              next
            end

            case ch
            when '"'
              in_quote = true
            when '<'
              angle_depth += 1
            when '>'
              angle_depth -= 1 if angle_depth.positive?
            when '('
              paren_depth += 1
            when ')'
              paren_depth -= 1 if paren_depth.positive?
            when '['
              bracket_depth += 1
            when ']'
              bracket_depth -= 1 if bracket_depth.positive?
            when '{'
              brace_depth += 1
            when '}'
              brace_depth -= 1 if brace_depth.positive?
            when ':'
              if angle_depth.zero? && paren_depth.zero? && bracket_depth.zero? && brace_depth.zero?
                return text[0...idx].strip
              end
            end

            idx += 1
          end

          text.strip
        end

        def apply_llhd_block_args(value_map:, target_block:, branch_args:)
          return value_map.dup if target_block.nil?

          mapped = value_map.dup
          block_args = Array(target_block[:args])
          Array(branch_args).each_with_index do |arg_token, idx|
            arg_spec = block_args[idx]
            next unless arg_spec

            if arg_spec[:array_type]
              mapped[arg_spec[:name]] = simplify_value(
                lookup_array_value(value_map, arg_token, arg_spec[:array_type]),
                assume_mux_condition_truth: false
              )
            else
              width = [arg_spec[:width].to_i, 1].max
              mapped[arg_spec[:name]] = simplify_value(
                lookup_value(value_map, arg_token, width: width),
                assume_mux_condition_truth: false
              )
            end
          end
          mapped
        end

        def seed_llhd_entry_block_args(value_map:, entry_block:)
          return value_map.dup if entry_block.nil?

          branch_args = Array(entry_block[:entry_args]).map { |token| normalize_value_token(token) }.reject(&:empty?)
          return value_map.dup if branch_args.empty?

          apply_llhd_block_args(
            value_map: value_map,
            target_block: entry_block,
            branch_args: branch_args
          )
        end

        def llhd_block_state_key(current_label:, block:, value_map:)
          if llhd_only_import?
            return [
              current_label,
              Array(block[:args]).map { |arg_spec| arg_spec[:name].to_s },
              value_map.keys.map(&:to_s).sort
            ]
          end

          arg_names = Array(block[:args]).map { |arg_spec| arg_spec[:name] }
          arg_state = arg_names.filter_map do |name|
            next unless value_map.key?(name)

            [name, expr_signature(value_map[name])]
          end
          external_state = llhd_block_external_state_tokens(block).sort.filter_map do |name|
            next unless value_map.key?(name)

            expr = value_map[name]
            next unless llhd_state_key_expr?(expr)

            [name, expr_signature(expr)]
          end
          [current_label, arg_state, external_state]
        end

        def llhd_state_key_expr?(expr, memo = {}.compare_by_identity)
          return false if expr.nil? || expr.width.to_i > 128
          return memo[expr] if memo.key?(expr)

          memo[expr] = false
          memo[expr] =
            case expr
            when IR::Signal, IR::Literal
              true
            when IR::UnaryOp
              llhd_state_key_expr?(expr.operand, memo)
            when IR::BinaryOp
              llhd_state_key_expr?(expr.left, memo) && llhd_state_key_expr?(expr.right, memo)
            when IR::Mux
              llhd_state_key_expr?(expr.condition, memo) &&
                llhd_state_key_expr?(expr.when_true, memo) &&
                llhd_state_key_expr?(expr.when_false, memo)
            when IR::Slice
              llhd_state_key_expr?(expr.base, memo)
            when IR::Resize
              llhd_state_key_expr?(expr.expr, memo)
            else
              false
            end
        end

        def llhd_block_external_state_tokens(block)
          cache = Thread.current[:rhdl_circt_import_llhd_block_state_tokens] ||= {}
          cache_key = [block.object_id, block[:terminator].to_s, Array(block[:instructions]).hash]
          return cache[cache_key] if cache.key?(cache_key)

          defined = Set.new(Array(block[:args]).map { |arg_spec| arg_spec[:name] })
          instruction_referenced = []
          terminator_referenced = []

          Array(block[:instructions]).each do |instruction|
            lhs_match = instruction.to_s.strip.match(/\A((?:#{SSA_TOKEN_PATTERN}(?:#\d+)?(?::\d+)?)(?:\s*,\s*#{SSA_TOKEN_PATTERN}(?:#\d+)?(?::\d+)?)*)\s*=/o)
            if lhs_match
              lhs_match[1].split(',').each do |entry|
                defined << normalize_value_token(entry.to_s.sub(/:\d+\z/, ''))
              end
            end

            instruction.to_s.scan(/#{LLHD_VALUE_TOKEN_PATTERN}/o) do |token|
              instruction_referenced << normalize_value_token(token)
            end
          end

          block[:terminator].to_s.scan(/#{LLHD_VALUE_TOKEN_PATTERN}/o) do |token|
            terminator_referenced << normalize_value_token(token)
          end

          cache[cache_key] = (
            instruction_referenced.reject { |token| defined.include?(token) } +
            terminator_referenced
          ).uniq
        end

        def one_shot_llhd_init_process?(process_lines)
          lines = Array(process_lines).map { |line| line.to_s.strip }.reject(&:empty?)
          return false if lines.empty?
          return false unless llhd_process_opener?(lines.first)
          return false unless lines.last == '}'
          body = lines[1...-1]
          return false if body.nil? || body.empty?
          return false if body.any? { |line| line.start_with?('llhd.wait ') || line.start_with?('cf.') }
          body.any? { |line| parse_llhd_halt(line) } &&
            body.all? { |line| parse_llhd_halt(line) || parse_llhd_drive(line) || line.match?(/\A\^bb\d+:/) }
        end

        def evaluate_combinational_statements(statements, env = {})
          result = env.dup
          Array(statements).each do |stmt|
            case stmt
            when IR::SeqAssign
              result[stmt.target.to_s] = stmt.expr
            when IR::If
              base = result.dup
              then_env = evaluate_combinational_statements(stmt.then_statements, base)
              else_env = evaluate_combinational_statements(stmt.else_statements, base)
              keys = (then_env.keys + else_env.keys + base.keys).uniq
              keys.each do |key|
                then_expr = then_env[key] || base[key]
                else_expr = else_env[key] || base[key]
                next if then_expr.nil? && else_expr.nil?

                if expr_equivalent?(then_expr, else_expr)
                  result[key] = then_expr || else_expr
                  next
                end

                width = [then_expr&.width.to_i, else_expr&.width.to_i, 1].max
                result[key] = IR::Mux.new(
                  condition: stmt.condition,
                  when_true: ensure_expr_with_width(then_expr, width: width),
                  when_false: ensure_expr_with_width(else_expr, width: width),
                  width: width
                )
              end
            end
          end
          result
        end

        def expr_equivalent?(lhs, rhs)
          return true if lhs.equal?(rhs)
          return false if lhs.nil? || rhs.nil?

          cache = Thread.current[:rhdl_circt_import_expr_equivalent_cache]
          cache_key = [lhs.object_id, rhs.object_id]
          if cache && cache.key?(cache_key)
            return cache[cache_key]
          end

          result = expr_signature(lhs) == expr_signature(rhs)
          if cache
            cache[cache_key] = result
            cache[[rhs.object_id, lhs.object_id]] = result
          end
          result
        end

        def expr_signature(expr)
          cache = Thread.current[:rhdl_circt_import_expr_signature_cache]
          active = Thread.current[:rhdl_circt_import_expr_signature_active]
          cache_key = expr.object_id
          if cache && cache.key?(cache_key)
            return cache[cache_key]
          end
          if active && active[cache_key]
            cycle = [:cycle, expr.class.name, expr.width.to_i, cache_key]
            cache[cache_key] = cycle if cache
            return cycle
          end

          active[cache_key] = true if active
          signature =
            case expr
            when IR::Signal
              [:signal, expr.name.to_s, expr.width.to_i]
            when IR::Literal
              [:literal, expr.value, expr.width.to_i]
            when IR::UnaryOp
              [:unary, expr.op, expr_signature(expr.operand), expr.width.to_i]
            when IR::BinaryOp
              [:binary, expr.op, expr_signature(expr.left), expr_signature(expr.right), expr.width.to_i]
            when IR::Mux
              [:mux, expr_signature(expr.condition), expr_signature(expr.when_true), expr_signature(expr.when_false), expr.width.to_i]
            when IR::Concat
              [:concat, Array(expr.parts).map { |part| expr_signature(part) }, expr.width.to_i]
            when IR::Slice
              [:slice, expr_signature(expr.base), expr.range&.first, expr.range&.last, expr.width.to_i]
            when IR::Resize
              [:resize, expr_signature(expr.expr), expr.width.to_i]
            when IR::Case
              [
                :case,
                expr_signature(expr.selector),
                expr.cases.to_h { |k, v| [k, expr_signature(v)] },
                expr_signature(expr.default),
                expr.width.to_i
              ]
            when IR::MemoryRead
              [:memory_read, expr.memory.to_s, expr_signature(expr.addr), expr.width.to_i]
            when ArrayForwardRef
              [:array_forward_ref, expr.token.to_s, expr.name.to_s, expr.length.to_i, expr.element_width.to_i]
            when DeferredArrayRead
              [
                :deferred_array_read,
                expr.base_token.to_s,
                expr.base_name.to_s,
                expr_signature(expr.addr),
                expr.length.to_i,
                expr.element_width.to_i
              ]
            when ArrayValue
              [
                :array_value,
                expr.length.to_i,
                expr.element_width.to_i,
                # Indexed writes share all untouched elements. Reuse their
                # interned signatures without re-entering the graph walk.
                Array(expr.elements).map { |element| (cache && cache[element.object_id]) || expr_signature(element) }
              ]
            when ArrayWriteCandidate
              [
                :array_write_candidate,
                expr_signature(expr.base_value),
                expr.base_token.to_s,
                expr.base_name.to_s,
                expr_signature(expr.index_expr),
                expr_signature(expr.new_element),
                expr.length.to_i,
                expr.element_width.to_i,
                expr.enable_expr ? expr_signature(expr.enable_expr) : nil,
                expr.hold_token.to_s,
                expr.hold_name.to_s
              ]
            else
              [:unknown, expr.class.name, expr.to_s]
            end
          return signature unless cache

          # A visited LLHD block hashes its argument signatures. Memoizing
          # nested arrays alone still hashes every path through a shared DAG.
          # Intern each node within this module so parent keys are shallow and
          # equal subexpressions share an ID even across different objects.
          ids = cache[:ids] ||= {}
          cache[cache_key] ||= ids[signature] ||= ids.size
        ensure
          active.delete(cache_key) if active
        end

        def collect_seq_targets(statements, acc = {})
          Array(statements).each do |stmt|
            case stmt
            when IR::SeqAssign
              acc[stmt.target.to_s] = stmt.expr
            when IR::If
              collect_seq_targets(stmt.then_statements, acc)
              collect_seq_targets(stmt.else_statements, acc)
            end
          end
          acc
        end

        def simplify_seq_statements(statements)
          Array(statements).map do |stmt|
            case stmt
            when IR::SeqAssign
              IR::SeqAssign.new(
                target: stmt.target,
                expr: simplify_expr(stmt.expr, assume_mux_condition_truth: false)
              )
            when IR::If
              IR::If.new(
                condition: simplify_expr(stmt.condition),
                then_statements: simplify_seq_statements(stmt.then_statements),
                else_statements: simplify_seq_statements(stmt.else_statements)
              )
            else
              stmt
            end
          end
        end

        def infer_llhd_process_reset(wait_term:, check_block:, value_map:, clock_name:)
          value_tokens = Array(wait_term[:value_tokens])
          return nil if value_tokens.length < 2

          value_tokens.each do |token|
            signal_expr = lookup_value(value_map, token, width: 1)
            next unless signal_expr.is_a?(IR::Signal)

            signal_name = signal_expr.name.to_s
            next if signal_name == clock_name.to_s

            edge = llhd_edge_kind(token, check_block)
            return { name: signal_name, active_low: edge == :falling } if edge
          end

          nil
        end

        # LLHD returns a separate value and write-enable for each drive.
        # Only an unconditional constant drive on the asserted branch is an
        # async preset. A disabled drive must retain its old value.
        def llhd_reset_values(statements, reset, values = {}, memo = {}.compare_by_identity)
          return {} unless reset

          statements.each do |stmt|
            case stmt
            when IR::SeqAssign
              value = llhd_reset_literal(stmt.expr, reset, memo)
              if value
                values[stmt.target.to_s] = value.value
              else
                values.delete(stmt.target.to_s)
              end
            when IR::If
              cond = llhd_reset_literal(stmt.condition, reset, memo)
              if cond
                selected = cond.value.zero? ? stmt.else_statements : stmt.then_statements
                llhd_reset_values(Array(selected), reset, values, memo)
              else
                collect_seq_targets([stmt]).each_key { |name| values.delete(name) }
              end
            end
          end
          values
        end

        def llhd_reset_literal(expr, reset, memo)
          return memo[expr] if memo.key?(expr)

          memo[expr] =
            case expr
            when IR::Literal then expr
            when IR::Signal
              if expr.name.to_s == reset[:name]
                import_literal(value: reset[:active_low] ? 0 : 1, width: 1)
              end
            when IR::Concat
              parts = expr.parts.map { |part| llhd_reset_literal(part, reset, memo) }
              fold_literal_concat(parts: parts, width: expr.width)
            when IR::Mux
              test = llhd_reset_literal(expr.condition, reset, memo)
              llhd_reset_literal(test.value.zero? ? expr.when_false : expr.when_true, reset, memo) if test
            when IR::BinaryOp
              left = llhd_reset_literal(expr.left, reset, memo)
              right = llhd_reset_literal(expr.right, reset, memo)
              if expr.op == :& && (literal_zero?(left) || literal_zero?(right))
                import_literal(value: 0, width: expr.width)
              elsif expr.op == :| && expr.width == 1 && (literal_one?(left) || literal_one?(right))
                import_literal(value: 1, width: 1)
              else
                fold_literal_binary_expr(left: left, right: right, op: expr.op, width: expr.width)
              end
            end
        end

        def explicit_register_reset(value_map, token, reset_value, kind, nets:, assigns:)
          # A synchronous reset can use a variable value. The process data
          # mux already represents it, without a constant register reset.
          if reset_value.nil?
            return if kind == :sync

            raise ArgumentError, 'an asynchronous reset requires a constant reset value'
          end

          expr = lookup_value(value_map, token, width: 1)
          if expr.is_a?(IR::BinaryOp) && (signal = expr.inverted_bit_signal)
            return { name: signal.name.to_s, active_low: true, reset_value: reset_value }
          end

          # A hardware reset must name a wire even if the input is an SSA
          # expression. Keep the expression on the wire for all its users.
          unless expr.is_a?(IR::Signal)
            return if kind == :sync

            expr = materialize_control_signal(token, expr, nets: nets, assigns: assigns)
            value_map[token] = expr
          end
          { name: expr.name.to_s, active_low: false, reset_value: reset_value }
        end

        def infer_implicit_clocked_reset(expr, reg_name:, clock_name:)
          simplified = simplify_expr(expr)
          return nil unless simplified.is_a?(IR::Mux)
          return nil unless signal_name_matches?(simplified.when_false, reg_name)

          outer_guard = unwrap_boolean_guard_expr(simplified.condition)
          if simplified.when_true.is_a?(IR::Mux) &&
             expr_signature(unwrap_boolean_guard_expr(simplified.when_true.condition)) == expr_signature(outer_guard) &&
             literal_zero?(simplified.when_true.when_false)
            data_reset = infer_active_low_zero_reset_from_expr(simplify_expr(simplified.when_true.when_true))
            return data_reset unless data_reset.nil?
          end

          return nil unless sequential_guard_matches_clock_expr?(outer_guard, clock_name)

          infer_active_low_zero_reset_from_expr(simplify_expr(simplified.when_true))
        end

        def infer_active_low_zero_reset_from_expr(expr)
          simplified = simplify_expr(expr)
          return nil unless simplified.is_a?(IR::BinaryOp) && simplified.op == :&

          if simplified.left.is_a?(IR::Signal) && !literal_zero?(simplified.right)
            return { name: simplified.left.name.to_s, active_low: true, reset_value: 0 }
          end
          if simplified.right.is_a?(IR::Signal) && !literal_zero?(simplified.left)
            return { name: simplified.right.name.to_s, active_low: true, reset_value: 0 }
          end

          nil
        end

        def signal_name_matches?(expr, name)
          expr.is_a?(IR::Signal) && expr.name.to_s == name.to_s
        end

        def literal_zero?(expr)
          expr.is_a?(IR::Literal) && expr.value.to_i.zero?
        end

        def literal_one?(expr)
          expr.is_a?(IR::Literal) && expr.value.to_i == 1
        end

        def sequential_guard_matches_clock_expr?(expr, clock_name)
          return false if clock_name.to_s.empty?

          simplified = unwrap_boolean_guard_expr(simplify_expr(expr))
          return true if signal_name_matches?(simplified, clock_name)

          return false unless simplified.is_a?(IR::BinaryOp)

          case simplified.op
          when :&
            (literal_one?(simplified.left) && sequential_guard_matches_clock_expr?(simplified.right, clock_name)) ||
              (literal_one?(simplified.right) && sequential_guard_matches_clock_expr?(simplified.left, clock_name))
          when :|
            left_matches = sequential_guard_matches_clock_expr?(simplified.left, clock_name)
            right_matches = sequential_guard_matches_clock_expr?(simplified.right, clock_name)
            (left_matches || literal_zero?(simplified.left)) &&
              (right_matches || literal_zero?(simplified.right)) &&
              (left_matches || right_matches)
          else
            false
          end
        end

        def unwrap_boolean_guard_expr(expr)
          simplified = simplify_expr(expr)
          return simplified unless simplified.is_a?(IR::Mux)
          return simplified unless literal_one?(simplified.when_true) && literal_zero?(simplified.when_false)

          simplify_expr(simplified.condition)
        end

        def prune_literal_assigns_for_clocked_targets(assigns, processes)
          seq_targets = Set.new
          Array(processes).each do |process|
            next unless process.clocked

            collect_seq_targets(process.statements).keys.each { |target| seq_targets << target.to_s }
          end
          return assigns if seq_targets.empty?

          Array(assigns).reject do |assign|
            target = assign.target.to_s
            next false unless seq_targets.include?(target)
            assign.expr.is_a?(IR::Literal)
          end
        end

        def parse_non_drive_process_instruction(instruction, value_map:, array_meta:, array_element_refs:, diagnostics:,
                                                line_no:, strict:)
          temp_assigns = []
          temp_regs = []
          temp_nets = []
          temp_memories = []
          temp_write_ports = []
          temp_sync_read_ports = []
          temp_processes = []
          temp_instances = []
          parse_body_line(
            instruction,
            value_map: value_map,
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            assigns: temp_assigns,
            regs: temp_regs,
            nets: temp_nets,
            memories: temp_memories,
            write_ports: temp_write_ports,
            sync_read_ports: temp_sync_read_ports,
            processes: temp_processes,
            instances: temp_instances,
            output_ports: [],
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict
          )
        end

        def build_llhd_drive_statements(parsed_drive:, value_map:, array_element_refs: {}, value_expr: nil, enable_expr: nil)
          # When the drive target is an array element reference (from llhd.sig.array_get),
          # rewrite the drive to target the parent array signal instead.
          if (element_ref = array_element_refs[parsed_drive[:target_token]])
            statements = []
            update_array_from_element_drive!(
              value_map: value_map,
              target_ref: element_ref,
              value_token: parsed_drive[:value_token],
              statements: statements
            )
            condition = enable_expr
            if condition.nil? && parsed_drive[:enable_token]
              condition = lookup_value(value_map, parsed_drive[:enable_token], width: 1)
            end
            return statements if condition.nil?

            condition = ensure_expr_with_width(condition, width: 1)
            return [] if condition.is_a?(IR::Literal) && condition.value.to_i.zero?
            return statements if condition.is_a?(IR::Literal) && condition.value.to_i != 0

            return [
              IR::If.new(
                condition: condition,
                then_statements: statements,
                else_statements: []
              )
            ]
          end

          target_expr = lookup_value(value_map, parsed_drive[:target_token], width: parsed_drive[:width])
          target_name = if target_expr.is_a?(IR::Signal)
                          target_expr.name.to_s
                        else
                          parsed_drive[:target_token].to_s.delete_prefix('%')
                        end
          return [] if target_name.nil? || target_name.empty?

          drive_expr = value_expr || lookup_value(value_map, parsed_drive[:value_token], width: parsed_drive[:width])
          drive_expr = pack_array_value(drive_expr)
          base_statements = [
            IR::SeqAssign.new(
              target: target_name,
              expr: ensure_expr_with_width(drive_expr, width: parsed_drive[:width])
            )
          ]

          condition = enable_expr
          if condition.nil? && parsed_drive[:enable_token]
            condition = lookup_value(value_map, parsed_drive[:enable_token], width: 1)
          end
          return base_statements if condition.nil?

          condition = ensure_expr_with_width(condition, width: 1)
          return [] if condition.is_a?(IR::Literal) && condition.value.to_i.zero?
          return base_statements if condition.is_a?(IR::Literal) && condition.value.to_i != 0

          [
            IR::If.new(
              condition: condition,
              then_statements: base_statements,
              else_statements: []
            )
          ]
        end

        def parse_llhd_drive(line)
          m = line.to_s.strip.match(
            /\Allhd\.drv\s+(#{SSA_TOKEN_PATTERN})\s*,\s*(#{LLHD_VALUE_TOKEN_PATTERN})\s+after\s+#{SSA_TOKEN_PATTERN}(?:\s+if\s+(#{LLHD_VALUE_TOKEN_PATTERN}))?\s*:\s*(.+)\z/o
          )
          return nil unless m
          width = mlir_type_width(m[4])
          return nil unless width

          {
            target_token: m[1],
            value_token: normalize_value_token(m[2]),
            enable_token: m[3] ? normalize_value_token(m[3]) : nil,
            width: width,
            process_token: m[2][/^%[^#]+/]
          }
        end

        def update_array_from_element_drive!(value_map:, target_ref:, value_token:, assigns: nil, statements: nil)
          return if target_ref.nil?

          array_token = target_ref.array_token.to_s
          array_name = target_ref.array_name.to_s
          length = [target_ref.length.to_i, 1].max
          element_width = [target_ref.element_width.to_i, 1].max
          total_width = length * element_width

          current_array = lookup_value(value_map, array_token, width: total_width)
          # For array signals, updates must be based on the live signal state,
          # not the declaration initializer literal snapshot.
          if current_array.is_a?(ArrayValue)
            current_array = IR::Signal.new(name: array_name, width: total_width)
          end
          index_width = [[Math.log2(length).ceil, 1].max, 1].max
          index_expr = ensure_expr_with_width(target_ref.index_expr, width: index_width)
          new_element = lookup_value(value_map, value_token, width: element_width)

          old_elements = array_elements_from_value(current_array, length: length, element_width: element_width)
          updated_elements = write_array_elements(
            elements: old_elements,
            index_expr: index_expr,
            new_element: new_element,
            element_width: element_width
          )
          updated_array = ArrayValue.new(
            elements: updated_elements,
            length: length,
            element_width: element_width
          )
          value_map[array_token] = updated_array

          assign_expr = pack_array_value(updated_array)
          if statements
            statements << IR::SeqAssign.new(target: array_name, expr: assign_expr)
          elsif assigns
            assigns << IR::Assign.new(target: array_name, expr: assign_expr)
          end
        end

        def rename_seqassign_target_statements(statements, old_name:, new_name:)
          Array(statements).map do |statement|
            case statement
            when IR::SeqAssign
              next statement unless statement.target.to_s == old_name

              IR::SeqAssign.new(target: new_name, expr: statement.expr)
            when IR::If
              IR::If.new(
                condition: statement.condition,
                then_statements: rename_seqassign_target_statements(
                  statement.then_statements,
                  old_name: old_name,
                  new_name: new_name
                ),
                else_statements: rename_seqassign_target_statements(
                  statement.else_statements,
                  old_name: old_name,
                  new_name: new_name
                )
              )
            else
              statement
            end
          end
        end

        def lookup_array_value(value_map, token, array_type)
          normalized = normalize_value_token(token)
          return value_map[normalized] if value_map.key?(normalized)

          if normalized.start_with?('%')
            Thread.current[:rhdl_circt_import_forward_refs_seen] = true
            return ArrayForwardRef.new(
              token: normalized,
              name: normalized.sub('%', ''),
              length: array_type[:len],
              element_width: array_type[:element_width]
            )
          end

          lookup_value(value_map, normalized, width: array_type[:total_width])
        end

        def parse_firmem_type(text)
          match = text.to_s.match(FIRMEM_TYPE_PATTERN)
          raise ArgumentError, "Invalid seq.firmem type: #{text}" unless match

          {
            depth: match[:depth].to_i,
            width: match[:width].to_i
          }
        end

        def array_base_matches?(value, base_token:, base_name:, total_width:)
          case value
          when ArrayForwardRef
            value.token.to_s == base_token.to_s
          when IR::Signal
            value.name.to_s == base_name.to_s && value.width.to_i == total_width.to_i
          else
            false
          end
        end

        def write_array_elements(elements:, index_expr:, new_element:, element_width:)
          entries = Array(elements)
          return entries if entries.empty?

          # Fold induction-variable arithmetic before deciding whether this
          # write needs a mux per element.
          index_expr = simplify_expr(index_expr, assume_mux_condition_truth: false)
          width = [index_expr.width.to_i, 1].max
          if index_expr.is_a?(IR::Literal)
            idx = [[index_expr.value.to_i, 0].max, entries.length - 1].min
            replacement = ensure_expr_with_width(new_element, width: element_width)
            return entries if entries[idx].equal?(replacement)

            out = entries.dup
            out[idx] = replacement
            return out
          end

          entries.each_with_index.map do |element, idx|
            cond = IR::BinaryOp.new(
              op: :==,
              left: index_expr,
              right: IR::Literal.new(value: idx, width: width),
              width: 1
            )
            IR::Mux.new(
              condition: cond,
              when_true: ensure_expr_with_width(new_element, width: element_width),
              when_false: ensure_expr_with_width(element, width: element_width),
              width: element_width
            )
          end
        end

        # A resultful LLHD process can probe its own RAM through a later SSA
        # declaration. Wait until those aliases are known before deciding which
        # updates can be implemented by a single memory write.
        def lower_large_array_writes(processes, value_map, regs, memories, write_ports)
          processes.delete_if do |process|
            next false unless process.clocked
            next false unless process.statements.any? { |s| s.is_a?(IR::SeqAssign) && s.expr.is_a?(ArrayWriteCandidate) }

            statements = process.statements.flat_map do |stmt|
              next stmt unless stmt.is_a?(IR::SeqAssign) && stmt.expr.is_a?(ArrayWriteCandidate)

              write = stmt.expr
              base = value_map[write.base_token]
              name = stmt.target.to_s
              unless base.is_a?(ArrayForwardRef) && base.name.to_s == name
                next IR::SeqAssign.new(target: stmt.target, expr: pack_array_value(write))
              end

              enable = write.enable_expr || import_literal(value: 1, width: 1)
              clear = write.clear_expr
              enable = merge_array_enable(invert_boolean_expr(clear), enable) if clear
              regs.reject! { |reg| reg.name.to_s == name }
              unless memories.any? { |memory| memory.name.to_s == name }
                memories << IR::Memory.new(name: name, depth: write.length, width: write.element_width, initial_data: [])
              end
              write_ports << IR::MemoryWritePort.new(
                memory: name, clock: process.clock, addr: write.index_expr, data: write.new_element, enable: enable
              )
              next [] unless clear

              build_memory_valid_words(base, write.index_expr, enable, clear, regs)
            end
            process.statements.replace(statements)
            statements.empty?
          end
        end

        # seq.firmem has no bulk clear. A reset clears one validity bit per
        # address, avoiding a write port per row or an array-wide shift.
        def build_memory_valid_words(base, addr, enable, clear, regs)
          word_index, bit_index = memory_valid_indices(base, addr)
          base.valid_words = []
          mask = IR::BinaryOp.new(op: :<<, left: import_literal(value: 1, width: 64), right: bit_index, width: 64)
          zero = import_literal(value: 0, width: 64)
          Array.new((base.length + 63) / 64) do |slot|
            name = "#{base.name}__valid_#{slot}"
            regs << IR::Reg.new(name: name, width: 64)
            word = import_signal(name: name, width: 64)
            base.valid_words << word
            selected = IR::BinaryOp.new(
              op: :==, left: word_index, right: import_literal(value: slot, width: word_index.width), width: 1
            )
            updated = IR::BinaryOp.new(op: :|, left: word, right: mask, width: 64)
            data = IR::Mux.new(
              condition: merge_array_enable(selected, enable), when_true: updated, when_false: word, width: 64
            )
            IR::SeqAssign.new(
              target: name, expr: IR::Mux.new(condition: clear, when_true: zero, when_false: data, width: 64)
            )
          end
        end

        def memory_valid_indices(base, addr)
          width = Math.log2(base.length).ceil
          addr = IR::Resize.new(expr: addr, width: width) if addr.width != width
          [
            IR::Slice.new(base: addr, range: (6...addr.width), width: addr.width - 6),
            IR::Slice.new(base: addr, range: (0..5), width: 6)
          ]
        end

        def read_valid_memory(base, addr, read)
          word_index, bit_index = memory_valid_indices(base, addr)
          word = select_array_element(elements: base.valid_words, index_expr: word_index, element_width: 64)
          bit = IR::BinaryOp.new(op: :>>, left: word, right: bit_index, width: 64)
          valid = IR::Slice.new(base: bit, range: (0..0), width: 1)
          IR::Mux.new(
            condition: valid, when_true: read, when_false: import_literal(value: 0, width: read.width), width: read.width
          )
        end

        def pack_array_value(value)
          case value
          when ArrayValue
            IR::Concat.new(parts: Array(value.elements).reverse, width: value.length.to_i * value.element_width.to_i)
          when ArrayForwardRef
            import_signal(name: value.name, width: value.width)
          when ArrayWriteCandidate
            IR::Concat.new(
              parts: Array(
                array_elements_from_value(value, length: value.length.to_i, element_width: value.element_width.to_i)
              ).reverse,
              width: value.width
            )
          else
            value
          end
        end

        def lookup_expr_value(value_map, token, width:)
          pack_array_value(lookup_value(value_map, token, width: width))
        end

        def process_signal_width(target:, expr:, input_ports:, output_ports:, nets:, regs:)
          width = expr.respond_to?(:width) ? expr.width.to_i : 0
          return width if width.positive?

          port = Array(input_ports).find { |p| p.name.to_s == target.to_s } ||
                 Array(output_ports).find { |p| p.name.to_s == target.to_s }
          return port.width.to_i if port

          reg = Array(regs).find { |r| r.name.to_s == target.to_s }
          return reg.width.to_i if reg

          net = Array(nets).find { |n| n.name.to_s == target.to_s }
          return net.width.to_i if net

          1
        end

        def process_target_declared?(target, input_ports:, output_ports:, regs:)
          return true if Array(input_ports).any? { |p| p.name.to_s == target.to_s }
          return true if Array(output_ports).any? { |p| p.name.to_s == target.to_s }
          return true if Array(regs).any? { |r| r.name.to_s == target.to_s }

          false
        end

        def parse_scf_if_block(lines, start_idx, value_map:, array_meta:, array_element_refs:, diagnostics:, line_no:,
                               strict:)
          header = normalize_body_line(lines[start_idx].to_s.strip)
          match = header.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*scf\.if\s+(#{SSA_TOKEN_PATTERN})\s*->\s*\(i(\d+)\)\s*\{\z/o)
          return nil unless match

          result_ssa = match[1]
          condition_ssa = match[2]
          result_width = match[3].to_i

          then_lines = []
          else_lines = []
          branch = :then

          idx = start_idx + 1
          depth = 1

          while idx < lines.length && depth.positive?
            line = lines[idx].to_s.strip

            if depth == 1 && line == '} else {'
              branch = :else
              idx += 1
              next
            end

            if line.end_with?('{')
              depth += 1
            elsif line == '}'
              depth -= 1
              break if depth.zero?
            end

            if depth.positive?
              if branch == :then
                then_lines << line
              else
                else_lines << line
              end
            end

            idx += 1
          end

          consumed = idx - start_idx + 1
          then_expr = evaluate_scf_branch_value(
            then_lines,
            value_map: value_map,
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict,
            expected_width: result_width
          )
          else_expr = evaluate_scf_branch_value(
            else_lines,
            value_map: value_map,
            array_meta: array_meta,
            array_element_refs: array_element_refs,
            diagnostics: diagnostics,
            line_no: line_no,
            strict: strict,
            expected_width: result_width
          )
          condition = lookup_value(value_map, condition_ssa, width: 1)

          if then_expr && else_expr
            value_map[result_ssa] = IR::Mux.new(
              condition: condition,
              when_true: then_expr,
              when_false: else_expr,
              width: result_width
            )
          else
            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported scf.if branch syntax, skipped: #{header}",
              line: line_no,
              column: 1,
              op: 'scf.if'
            )
          end

          consumed
        end

        def evaluate_scf_branch_value(lines, value_map:, array_meta:, array_element_refs:, diagnostics:, line_no:,
                                      strict:, expected_width:)
          yield_token = nil
          temp_assigns = []
          temp_regs = []
          temp_nets = []
          temp_memories = []
          temp_write_ports = []
          temp_sync_read_ports = []
          temp_processes = []
          temp_instances = []

          lines.each do |line|
            body = normalize_body_line(line)
            next if body.empty? || body.start_with?('//')

            if (m = body.match(/\Ascf\.yield\s+(.+)\s*:\s*i\d+\z/))
              yield_token = normalize_value_token(m[1])
              next
            end

            parse_body_line(
              body,
              value_map: value_map,
              array_meta: array_meta,
              array_element_refs: array_element_refs,
              assigns: temp_assigns,
              regs: temp_regs,
              nets: temp_nets,
              memories: temp_memories,
              write_ports: temp_write_ports,
              sync_read_ports: temp_sync_read_ports,
              processes: temp_processes,
              instances: temp_instances,
              output_ports: [],
              diagnostics: diagnostics,
              line_no: line_no,
              strict: strict
            )
          end

          return nil if yield_token.nil? || yield_token.empty?

          lookup_value(value_map, yield_token, width: expected_width)
        end

        def parse_input_ports(raw, diagnostics, line_no, directional: false)
          return [] if raw.nil? || raw.strip.empty?

          split_top_level_csv(raw).filter_map do |entry|
            token = strip_trailing_attr_dict(entry.to_s.strip)
            m = token.match(/\A(?:in\s+)?%?([A-Za-z0-9_$.]+)\s*:\s*i(\d+)\z/)
            if !m && directional && token.match?(/\Aout\s+%?[A-Za-z0-9_$.]+\s*:\s*i\d+\z/)
              next
            end
            unless m
              diagnostics << Diagnostic.new(
                severity: :error,
                message: "Invalid input port syntax: #{entry.strip}",
                line: line_no,
                column: 1,
                op: 'hw.module'
              )
              next
            end

            IR::Port.new(name: m[1], direction: :in, width: m[2].to_i)
          end
        end

        def parse_module_parameters(raw, diagnostics, line_no)
          return {} if raw.nil? || raw.strip.empty?

          params = {}
          split_top_level_csv(raw).each do |entry|
            token = entry.to_s.strip
            if (m = token.match(/\A([A-Za-z0-9_$.]+)\s*:\s*i\d+\s*=\s*(-?\d+)\z/))
              params[m[1]] = m[2].to_i
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unsupported hw.module parameter syntax: #{token}",
                line: line_no,
                column: 1,
                op: 'hw.module'
              )
            end
          end

          params
        end

        def parse_output_ports(raw, diagnostics, line_no, directional: false)
          return [] if raw.nil? || raw.strip.empty?

          split_top_level_csv(raw).filter_map do |entry|
            token = strip_trailing_attr_dict(entry.to_s.strip)
            m = token.match(/\A(?:out\s+)?%?([A-Za-z0-9_$.]+)\s*:\s*i(\d+)\z/)
            if !m && directional && token.match?(/\Ain\s+%?[A-Za-z0-9_$.]+\s*:\s*i\d+\z/)
              next
            end
            unless m
              diagnostics << Diagnostic.new(
                severity: :error,
                message: "Invalid output port syntax: #{entry.strip}",
                line: line_no,
                column: 1,
                op: 'hw.module'
              )
              next
            end

            IR::Port.new(name: m[1], direction: :out, width: m[2].to_i)
          end
        end

        def parse_body_line(body, signal_seeds: nil, value_map:, array_meta:, array_element_refs:, assigns:, regs:, nets:,
                            memories:, write_ports:, sync_read_ports:, processes:, instances:, output_ports:,
                            diagnostics:, line_no:, strict: false)
          body = normalize_body_line(body)
          return if body.empty? || body.start_with?('//')
          return if body.start_with?('dbg.variable ')
          return if body.match?(/\A\^bb\d+(?:\([^)]*\))?:/)
          return if body == '{' || body == '}'
          return if body.start_with?('cf.br ') || body.start_with?('cf.cond_br ')
          return if llhd_process_opener?(body)
          return if body.start_with?('llhd.wait ')
          return if parse_llhd_halt(body)
          return if body == 'llhd.yield'

          if (op = fast_body_op(body))
            case op
            when 'hw.constant'
              return if fast_parse_hw_constant_line(body, value_map: value_map, diagnostics: diagnostics, line_no: line_no, strict: strict)
            when 'comb.extract'
              return if fast_parse_comb_extract_line(body, value_map: value_map)
            when 'comb.icmp'
              return if fast_parse_comb_icmp_line(body, value_map: value_map, diagnostics: diagnostics, line_no: line_no, strict: strict)
            when 'comb.mux'
              return if fast_parse_comb_mux_line(body, value_map: value_map, assigns: assigns,
                                                nets: nets, regs: regs, output_ports: output_ports)
            when 'comb.and', 'comb.or', 'comb.xor', 'comb.add', 'comb.sub', 'comb.mul', 'comb.shru', 'comb.shl',
                 'comb.shrs', 'comb.shr_s', 'comb.shr_u', 'comb.divs', 'comb.divu', 'comb.mods', 'comb.modu'
              return if fast_parse_comb_binary_line(body, value_map: value_map, diagnostics: diagnostics, line_no: line_no, strict: strict)
            when 'comb.concat'
              return if fast_parse_comb_concat_line(body, value_map: value_map, diagnostics: diagnostics, line_no: line_no, strict: strict)
            when 'hw.output'
              return if fast_parse_hw_output_line(body, value_map: value_map, assigns: assigns, output_ports: output_ports)
            end
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*arith\.constant\s+(-?\d+|true|false)(?:\s*:\s*(.+))?\z/o))
            literal_value = case m[2]
                            when 'true' then 1
                            when 'false' then 0
                            else m[2].to_i
                            end

            width = if m[3]
                      mlir_type_width(m[3]) || 1
                    elsif %w[true false].include?(m[2])
                      1
                    else
                      [literal_value.to_i.bit_length, 1].max
                    end

            value_map[m[1]] = IR::Literal.new(value: literal_value, width: width)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*arith\.select\s+(#{SSA_TOKEN_PATTERN})\s*,\s*(.+)\s*:\s*(.+)\z/o))
            operands = split_top_level_csv(m[3])
            return if operands.length != 2

            width = mlir_type_width(m[4]) || 1
            value_map[m[1]] = IR::Mux.new(
              condition: lookup_value(value_map, m[2], width: 1),
              when_true: lookup_value(value_map, operands[0], width: width),
              when_false: lookup_value(value_map, operands[1], width: width),
              width: width
            )
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*arith\.xori\s+(.+)\s*,\s*(.+)\s*:\s*(.+)\z/o))
            width = mlir_type_width(m[4]) || 1
            value_map[m[1]] = IR::BinaryOp.new(
              op: :^,
              left: lookup_value(value_map, m[2], width: width),
              right: lookup_value(value_map, m[3], width: width),
              width: width
            )
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*arith\.extui\s+(.+)\s*:\s*(.+)\s+to\s+(.+)\z/o))
            in_width = mlir_type_width(m[3]) || 1
            out_width = mlir_type_width(m[4]) || in_width
            value_map[m[1]] = IR::Resize.new(
              expr: lookup_value(value_map, m[2], width: in_width),
              width: out_width
            )
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*llhd\.constant_time\s+<.*>\z/o))
            value_map[m[1]] = IR::Literal.new(value: 0, width: 1)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.array_create\s+(.+)\s*:\s*i(\d+)\z/o))
            element_width = m[3].to_i
            # CIRCT prints array literals in packed/high-to-low order, while
            # hw.array_get index 0 addresses the least-significant element.
            elements = split_top_level_csv(m[2]).map { |token| lookup_value(value_map, token, width: element_width) }.reverse
            value_map[m[1]] = ArrayValue.new(
              elements: elements,
              length: elements.length,
              element_width: element_width
            )
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.aggregate_constant\s+\[(.+)\]\s*:\s*(!hw\.array<\d+xi\d+>)\z/o))
            array_type = parse_array_type(m[3])
            elements = split_top_level_csv(m[2]).map do |token|
              lookup_value(value_map, token, width: array_type[:element_width])
            end.reverse
            value_map[m[1]] = ArrayValue.new(
              elements: elements,
              length: array_type[:len],
              element_width: array_type[:element_width]
            )
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.array_slice\s+(#{SSA_TOKEN_PATTERN})\[(#{SSA_TOKEN_PATTERN})\]\s*:\s*\((!hw\.array<\d+xi\d+>)\)\s*->\s*(!hw\.array<\d+xi\d+>)\z/o))
            source = parse_array_type(m[4])
            slice = parse_array_type(m[5])
            array = lookup_array_value(value_map, m[2], source)
            index_width = [Math.log2(source[:len]).ceil, 1].max
            start = lookup_value(value_map, m[3], width: index_width)
            elements = Array.new(slice[:len]) do |offset|
              # CIRCT prints some unsigned offsets as negative bit patterns.
              index = if start.is_a?(IR::Literal)
                        import_literal(value: (start.value + offset) & ((1 << index_width) - 1), width: index_width)
                      else
                        IR::BinaryOp.new(op: :+, left: start, right: import_literal(value: offset, width: index_width), width: index_width)
                      end
              read_array_value(value: array, index_expr: index, length: source[:len], element_width: source[:element_width])
            end
            value_map[m[1]] = ArrayValue.new(elements: elements, length: slice[:len], element_width: slice[:element_width])
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.array_get\s+(#{SSA_TOKEN_PATTERN})\[(#{SSA_TOKEN_PATTERN})\]\s*:\s*(!hw\.array<\d+xi\d+>)\s*,\s*i(\d+)\z/o))
            array_type = parse_array_type(m[4])
            index_width = m[5].to_i
            array_value = lookup_array_value(value_map, m[2], array_type)
            index_expr = lookup_value(value_map, m[3], width: index_width)
            value_map[m[1]] = read_array_value(
              value: array_value,
              index_expr: index_expr,
              length: array_type[:len],
              element_width: array_type[:element_width]
            )
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.array_inject\s+(#{SSA_TOKEN_PATTERN})\[(#{SSA_TOKEN_PATTERN})\],\s*(.+)\s*:\s*(!hw\.array<\d+xi\d+>)\s*,\s*i(\d+)\z/o))
            array_type = parse_array_type(m[5])
            array_value = lookup_array_value(value_map, m[2], array_type)
            index_expr = lookup_value(value_map, m[3], width: m[6].to_i)
            new_element = lookup_value(value_map, m[4], width: array_type[:element_width])
            value_map[m[1]] = if array_value.is_a?(ArrayForwardRef)
                                ArrayWriteCandidate.new(
                                  base_value: array_value,
                                  base_token: array_value.token,
                                  base_name: array_value.name,
                                  index_expr: ensure_expr_with_width(index_expr, width: m[6].to_i),
                                  new_element: ensure_expr_with_width(new_element, width: array_type[:element_width]),
                                  length: array_type[:len],
                                  element_width: array_type[:element_width],
                                  enable_expr: nil,
                                  hold_token: nil,
                                  hold_name: nil
                                )
                              else
                                old_elements = array_elements_from_value(
                                  array_value,
                                  length: array_type[:len],
                                  element_width: array_type[:element_width]
                                )
                                updated_elements = write_array_elements(
                                  elements: old_elements,
                                  index_expr: index_expr,
                                  new_element: new_element,
                                  element_width: array_type[:element_width]
                                )
                                if updated_elements.equal?(old_elements) && array_value.is_a?(ArrayValue)
                                  array_value
                                else
                                  ArrayValue.new(
                                    elements: updated_elements,
                                    length: array_type[:len],
                                    element_width: array_type[:element_width]
                                  )
                                end
                              end
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.wire\s+(#{SSA_TOKEN_PATTERN})(?:\s+name\s+"[^"]*")?\s*:\s*i(\d+)\z/o))
            value_map[m[1]] = lookup_value(value_map, m[2], width: m[3].to_i)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.bitcast\s+(.+)\s*:\s*\((.+)\)\s*->\s*(.+)\z/o))
            source_token = normalize_value_token(strip_trailing_attr_dict(m[2].strip))
            from_type = m[3].strip
            to_type = m[4].strip

            if (array_type = array_type_from_string(to_type))
              source_width = integer_type_width(from_type) || array_type[:total_width]
              source_value = lookup_value(value_map, source_token, width: source_width)
              elements = array_elements_from_value(
                source_value,
                length: array_type[:len],
                element_width: array_type[:element_width]
              )
              value_map[m[1]] = ArrayValue.new(
                elements: elements,
                length: array_type[:len],
                element_width: array_type[:element_width]
              )
              return
            end

            if (array_type = array_type_from_string(from_type))
              array_value = lookup_value(value_map, source_token, width: array_type[:total_width])
              elements = array_elements_from_value(
                array_value,
                length: array_type[:len],
                element_width: array_type[:element_width]
              )
              value_map[m[1]] = IR::Concat.new(parts: elements.reverse, width: array_type[:total_width])
              return
            end
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*llhd\.sig(?:\s+name\s+"([^"]+)")?\s+(.+)\s*:\s*(!hw\.array<\d+xi\d+>)\z/o))
            signal_name = (m[2] && !m[2].empty?) ? m[2] : m[1].sub('%', '')
            array_type = parse_array_type(m[4])
            # Parse initializer for side effects/value-map seeding, but model the
            # signal as a live array-backed reference so later array_get/array_inject
            # operations can preserve memory structure instead of flattening to a
            # packed vector immediately.
            seed = lookup_value(value_map, m[3].strip, width: array_type[:total_width])
            signal_seeds[signal_name] = seed if signal_seeds && seed.is_a?(ArrayValue)
            value_map[m[1]] = ArrayForwardRef.new(
              token: m[1],
              name: signal_name.to_s,
              length: array_type[:len],
              element_width: array_type[:element_width]
            )
            array_meta[m[1]] = ArrayMeta.new(
              token: m[1],
              name: signal_name.to_s,
              length: array_type[:len],
              element_width: array_type[:element_width]
            )
            nets << IR::Net.new(name: signal_name, width: array_type[:total_width]) unless nets.any? { |n| n.name.to_s == signal_name.to_s }
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*llhd\.sig(?:\s+name\s+"([^"]+)")?\s+(.+)\s*:\s*i(\d+)\z/o))
            width = m[4].to_i
            signal_name = (m[2] && !m[2].empty?) ? m[2] : m[1].sub('%', '')
            value_map[m[1]] = IR::Signal.new(name: signal_name, width: width)
            nets << IR::Net.new(name: signal_name, width: width) unless nets.any? { |n| n.name.to_s == signal_name.to_s }
            seed = lookup_value(value_map, m[3].strip, width: width)
            signal_seeds[signal_name] = seed if signal_seeds && seed.is_a?(IR::Literal)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*llhd\.prb\s+(#{SSA_TOKEN_PATTERN})\s*:\s*(.+)\z/o))
            type = m[3].strip
            width = integer_type_width(type) || array_type_from_string(type)&.dig(:total_width) || 1
            value_map[m[1]] = lookup_value(value_map, m[2], width: width)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*llhd\.sig\.array_get\s+(#{SSA_TOKEN_PATTERN})\[(#{SSA_TOKEN_PATTERN})\]\s*:\s*<\s*!hw\.array<(\d+)xi(\d+)>\s*>\z/o))
            length = m[4].to_i
            element_width = m[5].to_i
            array_type = {
              len: length,
              element_width: element_width,
              total_width: length * element_width
            }
            array_value = lookup_array_value(value_map, m[2], array_type)
            index_expr = lookup_value(value_map, m[3], width: [(Math.log2(length).ceil), 1].max)
            value_map[m[1]] = read_array_value(
              value: array_value,
              index_expr: index_expr,
              length: length,
              element_width: element_width
            )
            if (meta = array_meta[m[2]])
              array_element_refs[m[1]] = ArrayElementRef.new(
                array_token: meta.token,
                array_name: meta.name,
                length: length,
                element_width: element_width,
                index_expr: index_expr
              )
            end
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*llhd\.sig\.extract\s+(#{SSA_TOKEN_PATTERN})\s+from\s+(#{SSA_TOKEN_PATTERN})\s*:\s*<i(\d+)>\s*->\s*<i(\d+)>\z/o))
            base = lookup_value(value_map, m[2], width: m[4].to_i)
            index_expr = lookup_value(value_map, m[3], width: m[4].to_i)
            if index_expr.is_a?(IR::Literal)
              idx = index_expr.value.to_i
              value_map[m[1]] = IR::Slice.new(base: base, range: (idx..idx), width: m[5].to_i)
            else
              base_width = m[4].to_i
              out_width = m[5].to_i
              shifted = IR::BinaryOp.new(
                op: :>>,
                left: ensure_expr_with_width(base, width: base_width),
                right: ensure_expr_with_width(index_expr, width: [index_expr.width.to_i, 1].max),
                width: base_width
              )
              value_map[m[1]] = if out_width >= base_width
                                  shifted
                                else
                                  IR::Slice.new(
                                    base: shifted,
                                    range: (0..(out_width - 1)),
                                    width: out_width
                                  )
                                end
            end
            return
          end

          if (m = body.match(/\Allhd\.drv\s+(#{SSA_TOKEN_PATTERN}),\s*(.+)\s+after\s+#{SSA_TOKEN_PATTERN}\s*:\s*(.+)\z/o))
            width = mlir_type_width(m[3])
            return unless width

            if (element_ref = array_element_refs[m[1]])
              update_array_from_element_drive!(
                value_map: value_map,
                target_ref: element_ref,
                value_token: m[2].strip,
                assigns: assigns
              )
              return
            end

            target_expr = lookup_value(value_map, m[1], width: width)
            driver = value_map[m[2].strip]
            if target_expr.is_a?(ArrayForwardRef) && driver.is_a?(ArrayForwardRef) &&
               memories.any? { |mem| mem.name == driver.name }
              # Multiple firreg drivers can write a shared LLHD signal through
              # a probe declared after the writes. Bind the probe to the bank,
              # never to a packed net with the same name as a memory.
              nets.reject! { |net| net.name.to_s == target_expr.name.to_s }
              value_map[m[1]] = driver
              return
            end
            target_name = target_expr.is_a?(IR::Signal) ? target_expr.name.to_s : m[1].sub('%', '')
            expr = lookup_expr_value(value_map, m[2].strip, width: width)
            return if expr.is_a?(IR::Signal) && expr.name.to_s == target_name
            assigns << IR::Assign.new(target: target_name, expr: expr)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.replicate\s+(#{SSA_TOKEN_PATTERN})\s*:\s*\(i(\d+)\)\s*->\s*i(\d+)\z/o))
            in_width = m[3].to_i
            out_width = m[4].to_i
            if in_width <= 0 || out_width <= 0 || (out_width % in_width) != 0
              diagnostics << Diagnostic.new(
                severity: strict ? :error : :warning,
                message: "Invalid comb.replicate width relation, skipped: #{body}",
                line: line_no,
                column: 1,
                op: 'comb.replicate'
              )
              return
            end

            part = lookup_value(value_map, m[2], width: in_width)
            repeat = out_width / in_width
            parts = Array.new(repeat) { part }
            value_map[m[1]] = IR::Concat.new(parts: parts, width: out_width)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.mux(?:\s+bin)?\s+(#{SSA_TOKEN_PATTERN}),\s*(#{SSA_TOKEN_PATTERN}),\s*(#{SSA_TOKEN_PATTERN})\s*:\s*(.+)\z/o))
            condition = lookup_value(value_map, m[2], width: 1)
            if (array_type = array_type_from_string(m[5]))
              when_true = lookup_array_value(value_map, m[3], array_type)
              when_false = lookup_array_value(value_map, m[4], array_type)
              if condition.is_a?(IR::Literal)
                value_map[m[1]] = condition.value.to_i.zero? ? when_false : when_true
                return
              end
              candidate =
                if when_true.is_a?(ArrayWriteCandidate) &&
                   array_base_matches?(
                     when_false,
                     base_token: when_true.base_token,
                     base_name: when_true.base_name,
                     total_width: array_type[:total_width]
                   )
                  ArrayWriteCandidate.new(
                    base_value: when_true.base_value,
                    base_token: when_true.base_token,
                    base_name: when_true.base_name,
                    index_expr: when_true.index_expr,
                    new_element: when_true.new_element,
                    length: when_true.length,
                    element_width: when_true.element_width,
                    enable_expr: condition,
                    hold_token: when_true.hold_token,
                    hold_name: when_true.hold_name
                  )
                elsif when_true.is_a?(ArrayWriteCandidate) && when_false.is_a?(ArrayForwardRef)
                  ArrayWriteCandidate.new(
                    base_value: when_true.base_value,
                    base_token: when_true.base_token,
                    base_name: when_true.base_name,
                    index_expr: when_true.index_expr,
                    new_element: when_true.new_element,
                    length: when_true.length,
                    element_width: when_true.element_width,
                    enable_expr: condition,
                    hold_token: when_false.token,
                    hold_name: when_false.name
                  )
                elsif when_false.is_a?(ArrayWriteCandidate) && when_true.is_a?(ArrayForwardRef)
                  ArrayWriteCandidate.new(
                    base_value: when_false.base_value,
                    base_token: when_false.base_token,
                    base_name: when_false.base_name,
                    index_expr: when_false.index_expr,
                    new_element: when_false.new_element,
                    length: when_false.length,
                    element_width: when_false.element_width,
                    enable_expr: invert_boolean_expr(condition),
                    hold_token: when_true.token,
                    hold_name: when_true.name
                  )
                end

              value_map[m[1]] = candidate || IR::Mux.new(
                condition: condition,
                when_true: pack_array_value(when_true),
                when_false: pack_array_value(when_false),
                width: array_type[:total_width]
              )
              return
            end

            width = mlir_type_width(m[5])
            return unless width

            when_true = lookup_expr_value(value_map, m[3], width: width)
            when_false = lookup_expr_value(value_map, m[4], width: width)
            value_map[m[1]] =
              if condition.is_a?(IR::Literal)
                condition.value.to_i.zero? ? when_false : when_true
              else
                IR::Mux.new(
                  condition: condition,
                  when_true: when_true,
                  when_false: when_false,
                  width: width
                )
              end
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.extract\s+(#{SSA_TOKEN_PATTERN})\s+from\s+(\d+)\s*:\s*\(i(\d+)\)\s*->\s*i(\d+)\z/o))
            low = m[3].to_i
            in_width = m[4].to_i
            out_width = m[5].to_i
            base = lookup_value(value_map, m[2], width: in_width)
            value_map[m[1]] =
              if base.is_a?(IR::Literal)
                mask = (1 << out_width) - 1
                IR::Literal.new(value: ((base.value.to_i >> low) & mask), width: out_width)
              else
                IR::Slice.new(
                  base: base,
                  range: (low..(low + out_width - 1)),
                  width: out_width
                )
              end
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.parity\s+(#{SSA_TOKEN_PATTERN})\s*:\s*i(\d+)\z/o))
            in_width = m[3].to_i
            if in_width <= 0
              diagnostics << Diagnostic.new(
                severity: strict ? :error : :warning,
                message: "Invalid comb.parity width, skipped: #{body}",
                line: line_no,
                column: 1,
                op: 'comb.parity'
              )
              return
            end

            source = lookup_value(value_map, m[2], width: in_width)
            value_map[m[1]] = build_parity_reduce(source: source, in_width: in_width)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.concat\s+(.+)\s*:\s*(.+)\z/o))
            tokens = split_top_level_csv(m[2])
            type_tokens = split_top_level_csv(m[3])
            widths = type_tokens.map { |t| t[/\Ai(\d+)\z/, 1] }.compact.map(&:to_i)
            if widths.length != tokens.length
              diagnostics << Diagnostic.new(
                severity: strict ? :error : :warning,
                message: "Invalid comb.concat arity/types, skipped: #{body}",
                line: line_no,
                column: 1,
                op: 'comb.concat'
              )
              return
            end

            parts = tokens.each_with_index.map { |tok, i| lookup_value(value_map, tok, width: widths[i]) }
            value_map[m[1]] = IR::Concat.new(parts: parts, width: widths.sum)
            return
          end

          if (m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*func\.call\s+@([A-Za-z0-9_$.]+)\(([^)]*)\)\s*:\s*\(([^)]*)\)\s*->\s*i(\d+)\z/o))
            result_ssa = m[1]
            callee = m[2]
            args = split_top_level_csv(m[3]).map { |token| normalize_value_token(token) }.reject(&:empty?)
            input_types = split_top_level_csv(m[4]).map(&:strip)
            output_width = m[5].to_i

            if callee == 'bit_reverse' && args.length == 1
              input_width = integer_type_width(input_types.first) || output_width
              arg_expr = lookup_value(value_map, args.first, width: input_width)
              parts = (0...output_width).map do |bit|
                IR::Slice.new(base: arg_expr, range: (bit..bit), width: 1)
              end
              value_map[result_ssa] = IR::Concat.new(parts: parts, width: output_width)
              return
            end

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported func.call target '#{callee}', skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'func.call'
            )
            return
          end

          if body.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*seq\.to_clock\b/o)
            return if parse_seq_to_clock_line(body, value_map: value_map, nets: nets, assigns: assigns)

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported seq.to_clock syntax, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'seq.to_clock'
            )
            return
          end

          if body.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*seq\.clock_inv\b/o)
            return if parse_seq_clock_inv_line(
              body,
              value_map: value_map,
              nets: nets,
              assigns: assigns
            )

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported seq.clock_inv syntax, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'seq.clock_inv'
            )
            return
          end

          if body.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*seq\.firmem\.read_port\b/o)
            return if parse_seq_firmem_read_port_line(
              body,
              value_map: value_map,
              regs: regs,
              sync_read_ports: sync_read_ports
            )

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported seq.firmem.read_port syntax, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'seq.firmem.read_port'
            )
            return
          end

          if body.match?(/\Aseq\.firmem\.write_port\b/)
            return if parse_seq_firmem_write_port_line(
              body,
              value_map: value_map,
              memories: memories,
              write_ports: write_ports
            )

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported seq.firmem.write_port syntax, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'seq.firmem.write_port'
            )
            return
          end

          if body.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*seq\.firmem\b/o)
            return if parse_seq_firmem_line(
              body,
              value_map: value_map,
              memories: memories
            )

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported seq.firmem syntax, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'seq.firmem'
            )
            return
          end

          if body.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*seq\.compreg\b/o)
            return if parse_seq_compreg_line(
              body,
              value_map: value_map,
              nets: nets,
              assigns: assigns,
              regs: regs,
              processes: processes,
              diagnostics: diagnostics,
              line_no: line_no
            )

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported seq.compreg syntax, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'seq.compreg'
            )
            return
          end

          if body.match?(/\A#{SSA_TOKEN_PATTERN}\s*=\s*seq\.firreg\b/o)
            return if parse_seq_firreg_line(
              body,
              value_map: value_map,
              nets: nets,
              assigns: assigns,
              regs: regs,
              memories: memories,
              write_ports: write_ports,
              processes: processes,
              diagnostics: diagnostics,
              line_no: line_no
            )

            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported seq.firreg syntax, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'seq.firreg'
            )
            return
          end

          if body.include?('hw.instance')
            return if parse_hw_instance_line(
              body,
              value_map: value_map,
              nets: nets,
              regs: regs,
              output_ports: output_ports,
              instances: instances,
              diagnostics: diagnostics,
              line_no: line_no
            )
          end

          return if body == 'hw.output'

          if (m = body.match(/\Ahw\.output\s+(.+)\s*:\s*(.+)\z/))
            values = split_top_level_csv(m[1])
            output_ports.each_with_index do |port, out_idx|
              next if values[out_idx].nil?
              expr = lookup_value(value_map, values[out_idx], width: port.width)
              # Skip self-referencing assigns (e.g. out <= Signal('out')) that arise
              # from LLHD signal overlays where llhd.prb feeds directly into hw.output.
              next if expr.is_a?(IR::Signal) && expr.name.to_s == port.name.to_s
              assigns << IR::Assign.new(target: port.name.to_s, expr: expr)
            end
            return
          end

          diagnostics << Diagnostic.new(
            severity: strict ? :error : :warning,
            message: "Unsupported MLIR line, skipped: #{body}",
            line: line_no,
            column: 1,
            op: 'parser'
          )
        end

        def fast_body_op(body)
          if body.start_with?('%')
            eq_idx = body.index('=')
            return nil unless eq_idx

            rhs = body[(eq_idx + 1)..].lstrip
            op_end = rhs.index(/[ \t]/) || rhs.length
            return rhs[0...op_end]
          end

          return 'hw.output' if body.start_with?('hw.output')

          nil
        end

        def fast_parse_hw_constant_line(body, value_map:, diagnostics:, line_no:, strict:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*hw\.constant\s+(0x[\da-fA-F]+|-?\d+|true|false)(?:\s*:\s*i(\d+))?\z/o)
          return false unless m

          literal_value = case m[2]
                          when 'true' then 1
                          when 'false' then 0
                          when /\A0x/ then m[2].to_i(16)
                          else m[2].to_i
                          end

          width = if m[3]
                    m[3].to_i
                  elsif %w[true false].include?(m[2])
                    1
                  else
                    diagnostics << Diagnostic.new(
                      severity: strict ? :error : :warning,
                      message: "Unsupported hw.constant without explicit width, skipped: #{body}",
                      line: line_no,
                      column: 1,
                      op: 'hw.constant'
                    )
                    return true
                  end

          # CIRCT prints signless iN constants with the high bit set using
          # negative decimal syntax. Signedness belongs to the consuming op.
          literal_value &= (1 << width) - 1 if literal_value.negative?
          value_map[m[1]] = import_literal(value: literal_value, width: width)
          true
        end

        def fast_parse_comb_extract_line(body, value_map:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.extract\s+(#{SSA_TOKEN_PATTERN})\s+from\s+(\d+)\s*:\s*\(i(\d+)\)\s*->\s*i(\d+)\z/o)
          return false unless m

          low = m[3].to_i
          in_width = m[4].to_i
          out_width = m[5].to_i
          value_map[m[1]] = IR::Slice.new(
            base: lookup_value(value_map, m[2], width: in_width),
            range: (low..(low + out_width - 1)),
            width: out_width
          )
          true
        end

        def fast_parse_comb_icmp_line(body, value_map:, diagnostics:, line_no:, strict:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.icmp\s+(?:bin\s+)?(\w+)\s+(.+)\s*:\s*i(\d+)\z/o)
          return false unless m

          pred_map = {
            'eq' => :==,
            'ne' => :'!=',
            'ceq' => :==,
            'cne' => :'!=',
            'ult' => :<,
            'ule' => :<=,
            'ugt' => :>,
            'uge' => :>=,
            'slt' => :slt,
            'sle' => :sle,
            'sgt' => :sgt,
            'sge' => :sge
          }

          pred = m[2]
          unless pred_map.key?(pred)
            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported comb.icmp predicate '#{pred}'#{strict ? '' : ', defaulting to eq'}",
              line: line_no,
              column: 1,
              op: 'comb.icmp'
            )
            return true if strict
          end

          operands = split_top_level_csv(m[3])
          if operands.length != 2
            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Invalid comb.icmp operand arity, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'comb.icmp'
            )
            return true
          end

          in_width = m[4].to_i
          value_map[m[1]] = IR::BinaryOp.new(
            op: pred_map.fetch(pred, :==),
            left: lookup_value(value_map, operands[0], width: in_width),
            right: lookup_value(value_map, operands[1], width: in_width),
            width: 1
          )
          true
        end

        def fast_parse_comb_mux_line(body, value_map:, assigns:, nets:, regs:, output_ports:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.mux(?:\s+bin)?\s+(#{SSA_TOKEN_PATTERN}),\s*(#{SSA_TOKEN_PATTERN}),\s*(#{SSA_TOKEN_PATTERN})\s*:\s*(.+)\z/o)
          return false unless m
          return false if array_type_from_string(m[5])

          width = mlir_type_width(m[5])
          return true unless width

          mux = IR::Mux.new(
            condition: lookup_value(value_map, m[2], width: 1),
            when_true: lookup_expr_value(value_map, m[3], width: width),
            when_false: lookup_expr_value(value_map, m[4], width: width),
            width: width
          )
          # A hold can be nested under a second mux (e.g. reset over set).
          # Preserve the net when its SSA name was read before it was defined.
          name = m[1].delete_prefix('%')
          if Thread.current[:rhdl_circt_unresolved]&.key?(m[1]) && IR.references_signal?(mux, name)
            declare_result_net!(nets: nets, regs: regs, output_ports: output_ports, name: name, width: width)
            assigns << IR::Assign.new(target: name, expr: mux)
            value_map[m[1]] = import_signal(name: name, width: width)
          else
            value_map[m[1]] = mux
          end
          true
        end

        def fast_parse_comb_binary_line(body, value_map:, diagnostics:, line_no:, strict:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.(add|sub|mul|divu|divs|modu|mods|and|or|xor|shl|shr_u|shr_s|shru|shrs)\s+(?:bin\s+)?(.+)\s*:\s*i(\d+)\z/o)
          return false unless m

          op_map = {
            'add' => :+,
            'sub' => :-,
            'mul' => :*,
            'divu' => :/,
            'divs' => :divs,
            'modu' => :%,
            'mods' => :mods,
            'and' => :&,
            'or' => :|,
            'xor' => :^,
            'shl' => :'<<',
            'shr_u' => :'>>',
            'shr_s' => :'>>>',
            'shru' => :'>>',
            'shrs' => :'>>>'
          }

          op_name = m[2]
          width = m[4].to_i
          operands = split_top_level_csv(m[3]).map { |token| normalize_value_token(token) }.reject(&:empty?)
          if operands.length < 2
            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Invalid comb.#{op_name} operand arity, skipped: #{body}",
              line: line_no,
              column: 1,
              op: "comb.#{op_name}"
            )
            return true
          end

          variadic_ok = %w[and or xor add mul].include?(op_name)
          if operands.length > 2 && !variadic_ok
            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Unsupported variadic comb.#{op_name}, skipped: #{body}",
              line: line_no,
              column: 1,
              op: "comb.#{op_name}"
            )
            return true
          end

          op_symbol = op_map[op_name] || op_name.to_sym
          exprs = operands.map { |token| lookup_value(value_map, token, width: width) }
          value_map[m[1]] = exprs.drop(1).reduce(exprs.first) do |lhs, rhs|
            IR::BinaryOp.new(op: op_symbol, left: lhs, right: rhs, width: width)
          end
          true
        end

        def fast_parse_comb_concat_line(body, value_map:, diagnostics:, line_no:, strict:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*comb\.concat\s+(.+)\s*:\s*(.+)\z/o)
          return false unless m

          tokens = split_top_level_csv(m[2])
          type_tokens = split_top_level_csv(m[3])
          widths = type_tokens.map { |t| t[/\Ai(\d+)\z/, 1] }.compact.map(&:to_i)
          if widths.length != tokens.length
            diagnostics << Diagnostic.new(
              severity: strict ? :error : :warning,
              message: "Invalid comb.concat arity/types, skipped: #{body}",
              line: line_no,
              column: 1,
              op: 'comb.concat'
            )
            return true
          end

          parts = tokens.each_with_index.map { |tok, i| lookup_value(value_map, tok, width: widths[i]) }
          value_map[m[1]] = IR::Concat.new(parts: parts, width: widths.sum)
          true
        end

        def fast_parse_hw_output_line(body, value_map:, assigns:, output_ports:)
          return true if body == 'hw.output'

          m = body.match(/\Ahw\.output\s+(.+)\s*:\s*(.+)\z/)
          return false unless m

          values = split_top_level_csv(m[1])
          output_ports.each_with_index do |port, out_idx|
            next if values[out_idx].nil?

            expr = lookup_value(value_map, values[out_idx], width: port.width)
            # Skip self-referencing assigns (e.g. out <= Signal('out')) that arise
            # from LLHD signal overlays where llhd.prb feeds directly into hw.output.
            next if expr.is_a?(IR::Signal) && expr.name.to_s == port.name.to_s
            assigns << IR::Assign.new(target: port.name.to_s, expr: expr)
          end
          true
        end

        def normalize_body_line(body)
          text = body.to_s.strip
          return text if text.empty?
          text = text.sub(/\s*\/\/.*\z/, '').strip
          return text if text.empty?

          loop do
            updated = strip_trailing_loc(text)
            updated = strip_trailing_attr_dict(updated)
            updated = strip_attr_dict_before_type(updated)
            break text if updated == text

            text = updated
          end
        end

        def strip_trailing_loc(text)
          # Legacy imports may carry a named location with a nested file
          # location. Quoted paths (including parentheses) are opaque here.
          return text unless text.include?('loc(')

          text.sub(/\s+loc(?<scope>\((?:[^"()]++|"(?:[^"\\]|\\.)*"|\g<scope>)*\))\s*\z/, '')
        end

        def strip_trailing_attr_dict(text)
          stripped = text.rstrip
          return stripped unless stripped.end_with?('}')

          close_idx = stripped.length - 1
          open_idx = matching_open_brace_index(stripped, close_idx)
          return stripped unless open_idx
          return stripped unless open_idx.positive? && stripped[open_idx - 1].match?(/\s/)

          stripped[0...open_idx].rstrip
        end

        def trailing_attr_string(text, key)
          stripped = text.to_s.rstrip
          return nil unless stripped.end_with?('}')

          close_idx = stripped.length - 1
          open_idx = matching_open_brace_index(stripped, close_idx)
          return nil unless open_idx

          attr_text = stripped[(open_idx + 1)...close_idx].to_s
          attr_text[/\b#{Regexp.escape(key.to_s)}\s*=\s*"([^"]+)"/, 1]
        end

        def strip_attr_dict_before_type(text)
          stripped = text.rstrip
          colon_idx = stripped.rindex(':')
          return stripped unless colon_idx

          close_idx = stripped.rindex('}', colon_idx)
          return stripped unless close_idx

          open_idx = matching_open_brace_index(stripped, close_idx)
          return stripped unless open_idx
          return stripped unless open_idx.positive? && stripped[open_idx - 1].match?(/\s/)

          between = stripped[(close_idx + 1)...colon_idx]
          return stripped unless between && between.strip.empty?

          "#{stripped[0...open_idx].rstrip} #{stripped[colon_idx..].lstrip}".strip
        end

        def matching_open_brace_index(text, close_idx)
          stack = []
          in_quote = false
          escaped = false

          text.each_char.with_index do |ch, idx|
            break if idx > close_idx

            if in_quote
              if escaped
                escaped = false
              elsif ch == '\\'
                escaped = true
              elsif ch == '"'
                in_quote = false
              end
              next
            end

            case ch
            when '"'
              in_quote = true
            when '{'
              stack << idx
            when '}'
              open = stack.pop
              return open if idx == close_idx
            end
          end

          nil
        end

        def parse_hw_instance_line(body, value_map:, nets:, regs:, output_ports:, instances:, diagnostics:, line_no:)
          m = body.match(
            /\A(?:(?<lhs>#{SSA_TOKEN_PATTERN}(?:\s*,\s*#{SSA_TOKEN_PATTERN})*)\s*=\s*)?hw\.instance\s+"(?<inst_name>[^"]+)"\s+(?:sym\s+@[A-Za-z0-9_$.]+\s+)?@(?<module>[A-Za-z0-9_$.]+)(?:<(?<params>[^>]*)>)?\((?<inputs>.*)\)\s*->\s*\((?<outputs>.*)\)(?:\s*\{.*\})?\s*\z/o
          )
          return false unless m

          lhs_values = parse_value_list(m[:lhs])
          input_conns = parse_instance_inputs(m[:inputs], value_map, diagnostics, line_no)
          output_conns, out_tokens = parse_instance_outputs(m[:outputs], lhs_values, diagnostics, line_no)
          return false if input_conns.nil? || output_conns.nil?
          parameters = parse_instance_parameters(m[:params], diagnostics, line_no)

          output_conns.each_with_index do |conn, idx|
            token = out_tokens[idx]
            width = infer_width_from_connection(conn, m[:outputs], idx)
            signal_name = conn.signal.to_s
            value_map[token] = IR::Signal.new(name: signal_name, width: width)
            declare_result_net!(
              nets: nets,
              regs: regs,
              output_ports: output_ports,
              name: signal_name,
              width: width
            )
          end

          instances << IR::Instance.new(
            name: m[:inst_name],
            module_name: m[:module],
            connections: input_conns + output_conns,
            parameters: parameters
          )
          true
        rescue StandardError => e
          raise if e.is_a?(Timeout::Error)

          diagnostics << Diagnostic.new(
            severity: :warning,
            message: "Failed parsing hw.instance at line #{line_no}: #{e.class}: #{e.message}",
            line: line_no,
            column: 1,
            op: 'hw.instance'
          )
          false
        end

        def parse_value_list(lhs)
          return [] if lhs.nil? || lhs.strip.empty?
          split_top_level_csv(lhs)
        end

        def parse_instance_parameters(raw_params, diagnostics, line_no)
          return {} if raw_params.nil? || raw_params.strip.empty?

          params = {}
          split_top_level_csv(raw_params).each do |entry|
            e = entry.strip
            if (m = e.match(/\A([A-Za-z0-9_$.]+)\s*:\s*i\d+\s*=\s*(-?\d+)\z/))
              params[m[1]] = m[2].to_i
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unsupported hw.instance parameter syntax: #{e}",
                line: line_no,
                column: 1,
                op: 'hw.instance'
              )
            end
          end

          params
        end

        def parse_instance_inputs(raw_inputs, value_map, diagnostics, line_no)
          return [] if raw_inputs.nil? || raw_inputs.strip.empty?

          split_top_level_csv(raw_inputs).map.with_index do |entry, index|
            e = strip_trailing_attr_dict(entry.to_s.strip)
            if (named = e.match(/\A([A-Za-z0-9_$.]+)\s*:\s*(#{SSA_TOKEN_PATTERN})\s*:\s*i(\d+)\z/o))
              IR::PortConnection.new(
                port_name: named[1],
                signal: lookup_value(value_map, named[2], width: named[3].to_i),
                direction: :in,
                width: named[3].to_i
              )
            elsif (unnamed = e.match(/\A(#{SSA_TOKEN_PATTERN})\s*:\s*i(\d+)\z/o))
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unnamed hw.instance input port at argument #{index + 1}; using arg#{index}",
                line: line_no,
                column: 1,
                op: 'hw.instance'
              )
              IR::PortConnection.new(
                port_name: "arg#{index}",
                signal: lookup_value(value_map, unnamed[1], width: unnamed[2].to_i),
                direction: :in,
                width: unnamed[2].to_i
              )
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unsupported hw.instance input syntax: #{e}",
                line: line_no,
                column: 1,
                op: 'hw.instance'
              )
              return nil
            end
          end
        end

        def parse_instance_outputs(raw_outputs, lhs_values, diagnostics, line_no)
          return [[], []] if raw_outputs.nil? || raw_outputs.strip.empty?

          entries = split_top_level_csv(raw_outputs).reject(&:empty?)
          lhs_tokens = if lhs_values.empty?
                         entries.each_index.map { |i| "%inst_out#{i}" }
                       else
                         lhs_values
                       end

          if lhs_tokens.length != entries.length
            diagnostics << Diagnostic.new(
              severity: :warning,
              message: "hw.instance output/result count mismatch: #{lhs_tokens.length} values for #{entries.length} outputs",
              line: line_no,
              column: 1,
              op: 'hw.instance'
            )
            return nil
          end

          conns = entries.map.with_index do |entry, index|
            token = strip_trailing_attr_dict(entry.to_s.strip)
            if (named = token.match(/\A([A-Za-z0-9_$.]+)\s*:\s*i(\d+)\z/))
              IR::PortConnection.new(
                port_name: named[1],
                signal: lhs_tokens[index].sub('%', ''),
                direction: :out,
                width: named[2].to_i
              )
            elsif token.match?(/\Ai\d+\z/)
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unnamed hw.instance output port at result #{index + 1}; using out#{index}",
                line: line_no,
                column: 1,
                op: 'hw.instance'
              )
              IR::PortConnection.new(
                port_name: "out#{index}",
                signal: lhs_tokens[index].sub('%', ''),
                direction: :out,
                width: token.delete_prefix('i').to_i
              )
            else
              diagnostics << Diagnostic.new(
                severity: :warning,
                message: "Unsupported hw.instance output syntax: #{entry}",
                line: line_no,
                column: 1,
                op: 'hw.instance'
              )
              return nil
            end
          end

          [conns, lhs_tokens]
        end

        def declare_result_net!(nets:, regs:, output_ports:, name:, width:)
          target = name.to_s
          return if target.empty?
          return if Array(output_ports).any? { |port| port.name.to_s == target }
          return if Array(nets).any? { |net| net.name.to_s == target }
          return if Array(regs).any? { |reg| reg.name.to_s == target }

          nets << IR::Net.new(name: target, width: width.to_i)
        end

        def infer_width_from_connection(conn, raw_outputs, idx)
          entries = split_top_level_csv(raw_outputs.to_s).reject(&:empty?)
          entry = strip_trailing_attr_dict(entries[idx].to_s.strip)
          if (m = entry.match(/\A(?:[A-Za-z0-9_$.]+\s*:\s*)?i(\d+)\z/))
            m[1].to_i
          else
            1
          end
        end

        def split_top_level_csv(raw)
          text = raw.to_s
          return [] if text.strip.empty?

          parts = []
          token = +''
          brace_depth = 0
          paren_depth = 0
          angle_depth = 0
          bracket_depth = 0
          in_quote = false
          escaped = false

          text.each_char do |ch|
            if in_quote
              token << ch
              if escaped
                escaped = false
              elsif ch == '\\'
                escaped = true
              elsif ch == '"'
                in_quote = false
              end
              next
            end

            case ch
            when '"'
              in_quote = true
              token << ch
            when '{'
              brace_depth += 1
              token << ch
            when '}'
              brace_depth = [brace_depth - 1, 0].max
              token << ch
            when '('
              paren_depth += 1
              token << ch
            when ')'
              paren_depth = [paren_depth - 1, 0].max
              token << ch
            when '<'
              angle_depth += 1
              token << ch
            when '>'
              angle_depth = [angle_depth - 1, 0].max
              token << ch
            when '['
              bracket_depth += 1
              token << ch
            when ']'
              bracket_depth = [bracket_depth - 1, 0].max
              token << ch
            when ','
              if brace_depth.zero? && paren_depth.zero? && angle_depth.zero? && bracket_depth.zero?
                parts << token.strip
                token = +''
              else
                token << ch
              end
            else
              token << ch
            end
          end

          stripped = token.strip
          parts << stripped unless stripped.empty?
          parts
        end

        # seq.compreg and scalar seq.firreg differ in assembly syntax,
        # but share one model for startup, reset polarity and clocked data.
        def record_scalar_register(parsed, out_token, reg_name:, width:, value_map:, nets:, assigns:, regs:, processes:,
                                   initial_value: nil)
          clock = clock_name_for_token(value_map, parsed.fetch(:clock))
          expr = lookup_expr_value(value_map, parsed.fetch(:data), width: width)
          kind = parsed.fetch(:reset_kind, :async)
          if (token = parsed[:reset])
            clear = lookup_expr_value(value_map, parsed.fetch(:reset_value), width: width)
            reg_reset = clear.value if clear.is_a?(IR::Literal)
            reset = explicit_register_reset(value_map, token, reg_reset, kind, nets: nets, assigns: assigns)
            expr = IR::Mux.new(condition: lookup_value(value_map, token, width: 1),
                               when_true: clear, when_false: expr, width: width)
          end
          expr = simplify_expr(expr, assume_mux_condition_truth: false)
          reset = infer_implicit_clocked_reset(expr, reg_name: reg_name, clock_name: clock) unless token

          regs << IR::Reg.new(name: reg_name, width: width, reset_value: reg_reset, initial_value: initial_value)
          processes << IR::Process.new(
            name: :seq_logic,
            statements: [IR::SeqAssign.new(target: reg_name, expr: expr)],
            clocked: true,
            clock: clock,
            reset: reset&.fetch(:name),
            reset_kind: kind,
            reset_active_low: reset&.fetch(:active_low) || false,
            reset_values: reset ? { reg_name => reset.fetch(:reset_value) } : {}
          )
          value_map[out_token] = IR::Signal.new(name: reg_name, width: width)
          true
        end

        def parse_seq_compreg_line(body, value_map:, nets:, assigns:, regs:, processes:, diagnostics:, line_no:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*seq\.compreg\s+(.+)\s*:\s*i(\d+)\z/o)
          return false unless m

          out_token = m[1]
          args = m[2].strip
          width = m[3].to_i

          # Drop optional trailing op attributes (for example, {sv.namehint = "q"}).
          args = strip_trailing_attr_dict(args)

          parsed = if (plain = args.match(/\A(#{SSA_TOKEN_PATTERN})\s*,\s*(#{SSA_TOKEN_PATTERN})\s*\z/o))
                     {
                       data: plain[1],
                       clock: plain[2],
                       reset: nil,
                       reset_value: nil
                     }
                   elsif (with_reset = args.match(/\A(#{SSA_TOKEN_PATTERN})\s*,\s*(#{SSA_TOKEN_PATTERN})\s+reset(?:\s+(async|sync))?\s+(#{SSA_TOKEN_PATTERN})\s*,\s*(#{SSA_TOKEN_PATTERN}|-?\d+|true|false)\s*\z/o))
                     {
                       data: with_reset[1],
                       clock: with_reset[2],
                       reset_kind: with_reset[3] == 'async' ? :async : :sync,
                       reset: with_reset[4],
                       reset_value: with_reset[5]
                     }
                   end

          return false unless parsed

          record_scalar_register(
            parsed, out_token, reg_name: out_token.sub('%', ''), width: width,
            value_map: value_map, nets: nets, assigns: assigns, regs: regs, processes: processes
          )
        rescue StandardError => e
          raise if e.is_a?(Timeout::Error)

          diagnostics << Diagnostic.new(
            severity: :warning,
            message: "Failed parsing seq.compreg at line #{line_no}: #{e.class}: #{e.message}",
            line: line_no,
            column: 1,
            op: 'seq.compreg'
          )
          false
        end

        def parse_seq_to_clock_line(body, value_map:, nets:, assigns:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*seq\.to_clock\s+(#{SSA_TOKEN_PATTERN})\z/o)
          return false unless m

          clock_expr = lookup_value(value_map, m[2], width: 1)
          if clock_expr.is_a?(IR::Signal)
            value_map[m[1]] = IR::Signal.new(name: clock_expr.name.to_s, width: 1)
            return true
          end

          value_map[m[1]] = materialize_control_signal(m[1], clock_expr, nets: nets, assigns: assigns)
          true
        end

        def materialize_control_signal(token, expr, nets:, assigns:)
          name = token.sub('%', '')
          nets << IR::Net.new(name: name, width: 1) unless nets.any? { |net| net.name.to_s == name }
          assigns << IR::Assign.new(target: name, expr: ensure_expr_with_width(expr, width: 1))
          IR::Signal.new(name: name, width: 1)
        end

        def parse_seq_clock_inv_line(body, value_map:, nets:, assigns:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*seq\.clock_inv\s+(#{SSA_TOKEN_PATTERN})\z/o)
          return false unless m

          clock_name = clock_name_for_token(value_map, m[2])
          inverted_name = m[1].sub('%', '')
          nets << IR::Net.new(name: inverted_name, width: 1) unless nets.any? { |net| net.name.to_s == inverted_name }
          assigns << IR::Assign.new(
            target: inverted_name,
            expr: IR::UnaryOp.new(
              op: :'~',
              operand: IR::Signal.new(name: clock_name, width: 1),
              width: 1
            )
          )
          value_map[m[1]] = IR::Signal.new(name: inverted_name, width: 1)
          true
        end

        def parse_seq_firmem_line(body, value_map:, memories:)
          # These are the latencies and read-before-write policies supported
          # by the memory ports. Do not silently drop other timing or init data.
          # CIRCT can assign the same display name to several memory banks.
          # Only the SSA result identifies the bank referenced by each port.
          m = body.match(/
            \A(#{SSA_TOKEN_PATTERN})\s*=\s*seq\.firmem\s+
            (?:name\s+"(?:[^"\\]|\\.)*"\s+)?
            ([01]),\s*1,\s*(?:undefined|old),\s*(?:undefined|port_order)
            \s*:\s*(#{FIRMEM_TYPE_TEXT_PATTERN})\z
          /x)
          return false unless m

          mem_type = parse_firmem_type(m[3])
          mem_name = m[1].sub('%', '')
          unless Array(memories).any? { |memory| memory.name.to_s == mem_name }
            memories << IR::Memory.new(
              name: mem_name,
              depth: mem_type[:depth],
              width: mem_type[:width],
              initial_data: []
            )
          end
          value_map[m[1]] = ArrayForwardRef.new(
            token: m[1],
            name: mem_name,
            length: mem_type[:depth],
            element_width: mem_type[:width],
            read_latency: m[2].to_i
          )
          true
        end

        def parse_seq_firmem_read_port_line(body, value_map:, regs:, sync_read_ports:)
          m = body.match(
            /\A(#{SSA_TOKEN_PATTERN})\s*=\s*seq\.firmem\.read_port\s+(#{SSA_TOKEN_PATTERN})\[(#{SSA_TOKEN_PATTERN})\],\s*clock\s+(#{SSA_TOKEN_PATTERN})(?:\s+enable\s+(#{SSA_TOKEN_PATTERN}))?\s*:\s*(#{FIRMEM_TYPE_TEXT_PATTERN})\z/o
          )
          return false unless m

          mem_type = parse_firmem_type(m[6])
          memory = value_map[m[2]]
          return false unless memory.is_a?(ArrayForwardRef) && !memory.read_latency.nil?

          width = mem_type[:width]
          addr_width = [Math.log2(mem_type[:depth]).ceil, 1].max
          addr = lookup_value(value_map, m[3], width: addr_width)
          enable = lookup_value(value_map, m[5], width: 1) if m[5]
          if memory.read_latency == 1
            target = m[1].delete_prefix('%')
            regs << IR::Reg.new(name: target, width: width)
            sync_read_ports << IR::MemorySyncReadPort.new(
              memory: memory.name, clock: clock_name_for_token(value_map, m[4]),
              addr: addr, data: target, enable: enable
            )
            value_map[m[1]] = import_signal(name: target, width: width)
          else
            expr = IR::MemoryRead.new(memory: memory.name, addr: addr, width: width)
            if enable
              expr = IR::Mux.new(condition: enable, when_true: expr,
                                 when_false: IR::Literal.new(value: 0, width: width), width: width)
            end
            value_map[m[1]] = expr
          end
          true
        end

        def parse_seq_firmem_write_port_line(body, value_map:, memories:, write_ports:)
          m = body.match(
            /\Aseq\.firmem\.write_port\s+(#{SSA_TOKEN_PATTERN})\[(#{SSA_TOKEN_PATTERN})\]\s*=\s*(#{SSA_TOKEN_PATTERN}),\s*clock\s+(#{SSA_TOKEN_PATTERN})(?:\s+enable\s+(#{SSA_TOKEN_PATTERN}))?\s*:\s*(#{FIRMEM_TYPE_TEXT_PATTERN})\z/o
          )
          return false unless m

          mem_type = parse_firmem_type(m[6])
          memory_name = m[1].sub('%', '')
          unless Array(memories).any? { |memory| memory.name.to_s == memory_name }
            memories << IR::Memory.new(
              name: memory_name,
              depth: mem_type[:depth],
              width: mem_type[:width],
              initial_data: []
            )
          end
          addr_width = [Math.log2(mem_type[:depth]).ceil, 1].max
          write_ports << IR::MemoryWritePort.new(
            memory: memory_name,
            clock: clock_name_for_token(value_map, m[4]),
            addr: lookup_value(value_map, m[2], width: addr_width),
            data: lookup_value(value_map, m[3], width: mem_type[:width]),
            enable: m[5] ? lookup_value(value_map, m[5], width: 1) : IR::Literal.new(value: 1, width: 1)
          )
          true
        end

        def parse_seq_firreg_line(body, value_map:, nets:, assigns:, regs:, memories:, write_ports:, processes:, diagnostics:, line_no:)
          m = body.match(/\A(#{SSA_TOKEN_PATTERN})\s*=\s*seq\.firreg\s+(.+)\s*:\s*(.+)\z/o)
          return false unless m

          out_token = m[1]
          raw_args = m[2].strip
          args = strip_trailing_attr_dict(raw_args)
          type = m[3].strip
          array_type = array_type_from_string(type)
          width = mlir_type_width(type)
          return false unless width

          initial_data = []
          initial_value = nil
          if (preset = args.match(/\s+preset\s+(0x[0-9a-fA-F]+|-?\d+)\z/))
            packed = Integer(preset[1])
            if array_type
              bits = array_type.fetch(:element_width)
              initial_data = unpack_initial_words(packed, array_type.fetch(:len), bits)
            else
              initial_value = packed & ((1 << width) - 1)
            end
            args = preset.pre_match
          end

          parsed = if (plain = args.match(/\A(.+?)\s+clock\s+(#{SSA_TOKEN_PATTERN})\s*\z/o))
                     {
                       data: plain[1],
                       clock: plain[2],
                       reset: nil,
                       reset_value: nil
                     }
                   elsif (with_reset = args.match(/\A(.+?)\s+clock\s+(#{SSA_TOKEN_PATTERN})\s+reset(?:\s+(async|sync))?\s+(#{SSA_TOKEN_PATTERN})\s*,\s*(#{SSA_TOKEN_PATTERN}|-?\d+|true|false)\s*\z/o))
                     {
                       data: with_reset[1],
                       clock: with_reset[2],
                       reset_kind: with_reset[3] == 'sync' ? :sync : :async,
                       reset: with_reset[4],
                       reset_value: with_reset[5]
                     }
                   end
          return false unless parsed

          reg_name = trailing_attr_string(raw_args, 'name') || out_token.sub('%', '')
          if array_type
            return false if parsed[:reset]

            array_value = lookup_array_value(value_map, parsed[:data], array_type)
            if array_value.is_a?(ArrayForwardRef) && memories.any? { |mem| mem.name == array_value.name }
              # A whole-array pipeline stage samples each row before any
              # clocked writes. A memory cannot be read as a single signal.
              depth = array_type[:len]
              bits = array_type[:element_width]
              clock = clock_name_for_token(value_map, parsed[:clock])
              memories << IR::Memory.new(name: reg_name, depth: depth, width: bits, initial_data: initial_data)
              depth.times do |idx|
                addr = import_literal(value: idx, width: [Math.log2(depth).ceil, 1].max)
                data = IR::MemoryRead.new(memory: array_value.name, addr: addr, width: bits)
                write_ports << IR::MemoryWritePort.new(
                  memory: reg_name, clock: clock, addr: addr, data: data, enable: import_literal(value: 1, width: 1)
                )
              end
              value_map[out_token] = ArrayForwardRef.new(
                token: out_token, name: reg_name, length: depth, element_width: bits
              )
              return true
            end
            if array_value.is_a?(ArrayWriteCandidate) &&
               (array_value.base_name.to_s == reg_name ||
                array_value.hold_token.to_s == out_token.to_s ||
                array_value.hold_name.to_s == reg_name)
              memory_name =
                if array_value.hold_token.to_s == out_token.to_s && !array_value.base_name.to_s.empty?
                  array_value.base_name.to_s
                else
                  reg_name
                end
              memories << IR::Memory.new(
                name: memory_name,
                depth: array_type[:len],
                width: array_type[:element_width],
                initial_data: initial_data
              ) unless Array(memories).any? { |memory| memory.name.to_s == memory_name }
              write_ports << IR::MemoryWritePort.new(
                memory: memory_name,
                clock: clock_name_for_token(value_map, parsed[:clock]),
                addr: ensure_expr_with_width(
                  array_value.index_expr,
                  width: [[Math.log2(array_type[:len]).ceil, 1].max, 1].max
                ),
                data: ensure_expr_with_width(array_value.new_element, width: array_type[:element_width]),
                enable: ensure_expr_with_width(array_value.enable_expr || import_literal(value: 1, width: 1), width: 1)
              )
              value_map[out_token] = ArrayForwardRef.new(
                token: out_token,
                name: memory_name,
                length: array_type[:len],
                element_width: array_type[:element_width]
              )
              return true
            end
          end

          record_scalar_register(
            parsed, out_token, reg_name: reg_name, width: width, initial_value: initial_value,
            value_map: value_map, nets: nets, assigns: assigns, regs: regs, processes: processes
          )
        rescue StandardError => e
          raise if e.is_a?(Timeout::Error)

          diagnostics << Diagnostic.new(
            severity: :warning,
            message: "Failed parsing seq.firreg at line #{line_no}: #{e.class}: #{e.message}",
            line: line_no,
            column: 1,
            op: 'seq.firreg'
          )
          false
        end

        def clock_name_for_token(value_map, token)
          clock_expr = lookup_value(value_map, token, width: 1)
          return clock_expr.name.to_s if clock_expr.respond_to?(:name) && clock_expr.name

          normalize_value_token(token).sub('%', '')
        end

        def lookup_value(value_map, token, width: 1)
          token = normalize_value_token(token)
          return value_map[token] if value_map.key?(token)
          return import_literal(value: 1, width: width) if token == 'true'
          return import_literal(value: 0, width: width) if token == 'false'

          unresolved = Thread.current[:rhdl_circt_unresolved]
          unresolved[token] = true if unresolved && !token.match?(/\A[+-]?\d+(?:\s*:\s*i\d+)?\z/)
          if token.start_with?('%')
            Thread.current[:rhdl_circt_import_forward_refs_seen] = true
            return import_signal(name: token.sub('%', ''), width: width)
          end

          import_literal(value: token.to_i, width: width)
        end

        def import_literal(value:, width:)
          cache = Thread.current[:rhdl_circt_import_literal_cache]
          literal_value = value.to_i
          literal_width = width.to_i
          return IR::Literal.new(value: literal_value, width: literal_width) unless cache

          cache[[literal_value, literal_width]] ||= IR::Literal.new(value: literal_value, width: literal_width)
        end

        def import_signal(name:, width:)
          signal_name = name.to_s
          signal_width = width.to_i
          # Temporary SSA names like rt_tmp_4_3 are reused heavily across modules in
          # imported designs such as AO486. Interning signals only by name/width lets
          # unrelated modules share the same IR::Signal object, which in turn corrupts
          # later equivalence/simplification passes that operate on object graphs from
          # the whole package at once. Keep literals interned, but always allocate a
          # fresh signal node per import site.
          IR::Signal.new(name: signal_name, width: signal_width)
        end

        def parse_array_type(text)
          match = text.to_s.match(ARRAY_TYPE_PATTERN)
          raise ArgumentError, "Invalid hw.array type: #{text}" unless match

          len = match[:len].to_i
          element_width = match[:width].to_i
          { len: len, element_width: element_width, total_width: len * element_width }
        end

        def array_type_from_string(text)
          return parse_array_type(text) if text.to_s.match?(ARRAY_TYPE_PATTERN)

          match = text.to_s.match(LLHD_ARRAY_TYPE_PATTERN)
          return nil unless match

          len = match[:len].to_i
          element_width = match[:width].to_i
          { len: len, element_width: element_width, total_width: len * element_width }
        end

        def integer_type_width(text)
          match = text.to_s.strip.match(/\Ai(\d+)\z/)
          return nil unless match

          match[1].to_i
        end

        def mlir_type_width(text)
          token = text.to_s.strip
          return integer_type_width(token) if integer_type_width(token)
          if (array_type = array_type_from_string(token))
            return array_type[:total_width]
          end

          if (m = token.match(/\A!llhd\.ref<i(\d+)>\z/))
            return m[1].to_i
          end
          if (m = token.match(/\A<\s*i(\d+)\s*>\z/))
            return m[1].to_i
          end

          nil
        end

        def array_elements_from_value(value, length:, element_width:)
          cache = Thread.current[:rhdl_circt_import_array_elements_cache]
          cache_key = [value.object_id, length.to_i, element_width.to_i]
          if cache && (cached = cache[cache_key])
            return cached
          end

          elements = case value
                     when IR::Literal
                       Array.new(length) do |idx|
                         import_literal(value: value.value.to_i[idx * element_width, element_width], width: element_width)
                       end
                     when ArrayValue
                       elems = value.elements.first(length)
                       if elems.length < length
                         elems + Array.new(length - elems.length) { import_literal(value: 0, width: element_width) }
                       else
                         elems
                       end
                     when IR::Mux
                       condition = simplify_expr(value.condition)
                       true_elements = array_elements_from_value(
                         value.when_true,
                         length: length,
                         element_width: element_width
                       )
                       false_elements = array_elements_from_value(
                         value.when_false,
                         length: length,
                         element_width: element_width
                       )
                       true_elements.zip(false_elements).map do |lhs, rhs|
                         lhs = simplify_expr(lhs)
                         rhs = simplify_expr(rhs)
                         if condition.is_a?(IR::Literal)
                           condition.value.to_i.zero? ? rhs : lhs
                         elsif expr_equivalent?(lhs, rhs)
                           lhs
                         else
                           IR::Mux.new(
                             condition: condition,
                             when_true: lhs,
                             when_false: rhs,
                             width: element_width
                           )
                         end
                       end
                     when ArrayWriteCandidate
                       base_elements = array_elements_from_value(
                         value.base_value,
                         length: length,
                         element_width: element_width
                       )
                       updates = write_array_elements(
                         elements: base_elements,
                         index_expr: ensure_expr_with_width(
                           value.index_expr,
                           width: [[Math.log2(length.to_i).ceil, 1].max, 1].max
                         ),
                         new_element: ensure_expr_with_width(value.new_element, width: element_width),
                         element_width: element_width
                       )
                       updates.each_with_index.map do |updated, idx|
                         if value.enable_expr
                           updated = IR::Mux.new(
                             condition: value.enable_expr, when_true: updated,
                             when_false: base_elements[idx], width: element_width
                           )
                         end
                         if value.clear_expr
                           updated = IR::Mux.new(
                             condition: value.clear_expr, when_true: import_literal(value: 0, width: element_width),
                             when_false: updated, width: element_width
                           )
                         end
                         updated
                       end
                     when ArrayForwardRef
                       base = import_signal(name: value.name, width: value.width)
                       Array.new(length) do |idx|
                         low = idx * element_width
                         IR::Slice.new(base: base, range: (low..(low + element_width - 1)), width: element_width)
                       end
                     else
                       base = ensure_expr_with_width(value, width: length * element_width)
                       Array.new(length) do |idx|
                         low = idx * element_width
                         IR::Slice.new(base: base, range: (low..(low + element_width - 1)), width: element_width)
                       end
                     end

          cache[cache_key] = elements if cache
          elements
        end

        def ensure_expr_with_width(value, width:)
          return value if value.is_a?(IR::Expr)

          case value
          when String, Symbol
            import_signal(name: value.to_s, width: width)
          else
            import_literal(value: 0, width: width)
          end
        end

        def select_array_element(elements:, index_expr:, element_width:)
          return import_literal(value: 0, width: element_width) if elements.empty?
          if index_expr.is_a?(IR::Literal)
            idx = [[index_expr.value.to_i, 0].max, elements.length - 1].min
            return elements[idx]
          end

          default_expr = elements[0]
          entries = elements.each_with_index.map { |element, idx| [idx, element] }
          index_width = [index_expr.width.to_i, 1].max
          build_index_select_tree(
            entries: entries,
            index_expr: index_expr,
            index_width: index_width,
            default_expr: default_expr,
            element_width: element_width
          )
        end

        def read_array_value(value:, index_expr:, length:, element_width:)
          case value
          when ArrayForwardRef
            Thread.current[:rhdl_circt_import_forward_refs_seen] = true
            DeferredArrayRead.new(
              base_token: value.token,
              base_name: value.name,
              addr: ensure_expr_with_width(index_expr, width: [index_expr.width.to_i, 1].max),
              length: length,
              element_width: element_width
            )
          when ArrayWriteCandidate
            index_width = [[Math.log2(length.to_i).ceil, 1].max, index_expr.width.to_i, value.index_expr.width.to_i].max
            read_index = ensure_expr_with_width(index_expr, width: index_width)
            write_index = ensure_expr_with_width(value.index_expr, width: index_width)
            fallback_read =
              if value.hold_name
                Thread.current[:rhdl_circt_import_forward_refs_seen] = true
                DeferredArrayRead.new(
                  base_token: value.hold_token || "%#{value.hold_name}",
                  base_name: value.hold_name,
                  addr: read_index,
                  length: length,
                  element_width: element_width
                )
              else
                read_array_value(
                  value: value.base_value,
                  index_expr: read_index,
                  length: length,
                  element_width: element_width
                )
              end

            condition = IR::BinaryOp.new(
              op: :==,
              left: read_index,
              right: write_index,
              width: 1
            )
            if value.enable_expr
              condition = combine_boolean_exprs(
                condition,
                ensure_expr_with_width(value.enable_expr, width: 1),
                op: :&
              )
            end
            condition = simplify_expr(condition)
            write_value = ensure_expr_with_width(value.new_element, width: element_width)
            return condition.value.to_i.zero? ? fallback_read : write_value if condition.is_a?(IR::Literal)

            IR::Mux.new(
              condition: condition,
              when_true: write_value,
              when_false: ensure_expr_with_width(fallback_read, width: element_width),
              width: element_width
            )
          else
            elements = array_elements_from_value(
              value,
              length: length,
              element_width: element_width
            )
            select_array_element(
              elements: elements,
              index_expr: index_expr,
              element_width: element_width
            )
          end
        end

        def build_index_select_tree(entries:, index_expr:, index_width:, default_expr:, element_width:)
          return default_expr if entries.empty?

          if entries.length == 1
            idx, element_expr = entries.first
            cond = IR::BinaryOp.new(
              op: :==,
              left: index_expr,
              right: IR::Literal.new(value: idx, width: index_width),
              width: 1
            )
            return IR::Mux.new(
              condition: cond,
              when_true: element_expr,
              when_false: default_expr,
              width: element_width
            )
          end

          mid = entries.length / 2
          left_entries = entries[0...mid]
          right_entries = entries[mid..]
          pivot = right_entries.first.first

          left_expr = build_index_select_tree(
            entries: left_entries,
            index_expr: index_expr,
            index_width: index_width,
            default_expr: default_expr,
            element_width: element_width
          )
          right_expr = build_index_select_tree(
            entries: right_entries,
            index_expr: index_expr,
            index_width: index_width,
            default_expr: default_expr,
            element_width: element_width
          )
          cond = IR::BinaryOp.new(
            op: :<,
            left: index_expr,
            right: IR::Literal.new(value: pivot, width: index_width),
            width: 1
          )
          IR::Mux.new(
            condition: cond,
            when_true: left_expr,
            when_false: right_expr,
            width: element_width
          )
        end

        def build_parity_reduce(source:, in_width:)
          return source if in_width == 1

          bits = Array.new(in_width) do |idx|
            IR::Slice.new(base: source, range: (idx..idx), width: 1)
          end
          fold_balanced_binary(bits, op: :^, width: 1)
        end

        def fold_balanced_binary(exprs, op:, width:)
          layer = Array(exprs)
          return IR::Literal.new(value: 0, width: width) if layer.empty?

          while layer.length > 1
            next_layer = []
            layer.each_slice(2) do |lhs, rhs|
              next_layer << if rhs
                              IR::BinaryOp.new(op: op, left: lhs, right: rhs, width: width)
                            else
                              lhs
                            end
            end
            layer = next_layer
          end
          layer.first
        end

        def normalize_value_token(token)
          text = token.to_s.strip
          return text if text.empty?

          loop do
            updated = strip_trailing_loc(text)
            updated = strip_trailing_attr_dict(updated)
            break text if updated == text

            text = updated.strip
          end
        end

        def declared_signal_names(input_ports, output_ports, nets, regs, memories = [])
          names = Set.new
          Array(input_ports).each { |port| names << port.name.to_s }
          Array(output_ports).each { |port| names << port.name.to_s }
          Array(nets).each { |net| names << net.name.to_s }
          Array(regs).each { |reg| names << reg.name.to_s }
          Array(memories).each { |memory| names << memory.name.to_s }
          names
        end

        def resolve_forward_refs_in_assigns(assigns, value_map:, declared_names:, memory_names:, signal_memo:, expr_memo:)
          Array(assigns).map do |assign|
            IR::Assign.new(
              target: assign.target,
              expr: resolve_forward_expr(
                assign.expr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              )
            )
          end
        end

        def resolve_forward_refs_in_processes(processes, value_map:, declared_names:, memory_names:, signal_memo:, expr_memo:)
          Array(processes).map do |process|
            statements = Array(process.statements).map do |stmt|
              resolve_forward_statement(
                stmt,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              )
            end

            process.with_statements(statements)
          end
        end

        def resolve_forward_refs_in_write_ports(write_ports, value_map:, declared_names:, memory_names:, signal_memo:, expr_memo:)
          Array(write_ports).map do |write_port|
            IR::MemoryWritePort.new(
              memory: write_port.memory,
              clock: write_port.clock,
              addr: resolve_forward_expr(
                write_port.addr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              ),
              data: resolve_forward_expr(
                write_port.data,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              ),
              enable: resolve_forward_expr(
                write_port.enable,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              )
            )
          end
        end

        def resolve_forward_refs_in_sync_read_ports(sync_read_ports, value_map:, declared_names:, memory_names:,
                                                    signal_memo:, expr_memo:)
          Array(sync_read_ports).map do |read_port|
            IR::MemorySyncReadPort.new(
              memory: read_port.memory,
              clock: read_port.clock,
              addr: resolve_forward_expr(
                read_port.addr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              ),
              data: read_port.data,
              enable: read_port.enable && resolve_forward_expr(
                read_port.enable,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              )
            )
          end
        end

        def resolve_forward_refs_in_instances(instances, value_map:, declared_names:, memory_names:, signal_memo:,
                                              expr_memo:)
          Array(instances).map do |inst|
            connections = Array(inst.connections).map do |conn|
              signal = conn.signal
              resolved_signal = if signal.is_a?(IR::Expr)
                                  resolve_forward_expr(
                                    signal,
                                    value_map: value_map,
                                    declared_names: declared_names,
                                    memory_names: memory_names,
                                    signal_memo: signal_memo,
                                    expr_memo: expr_memo
                                  )
                                else
                                  signal
                                end
              IR::PortConnection.new(
                port_name: conn.port_name,
                signal: resolved_signal,
                direction: conn.direction,
                width: conn.width
              )
            end

            IR::Instance.new(
              name: inst.name,
              module_name: inst.module_name,
              connections: connections,
              parameters: inst.parameters
            )
          end
        end

        def resolve_forward_statement(stmt, value_map:, declared_names:, memory_names:, signal_memo:, expr_memo:)
          case stmt
          when IR::SeqAssign
            IR::SeqAssign.new(
              target: stmt.target,
              expr: resolve_forward_expr(
                stmt.expr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              )
            )
          when IR::If
            IR::If.new(
              condition: resolve_forward_expr(
                stmt.condition,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo
              ),
              then_statements: Array(stmt.then_statements).map do |inner|
                resolve_forward_statement(
                  inner,
                  value_map: value_map,
                  declared_names: declared_names,
                  memory_names: memory_names,
                  signal_memo: signal_memo,
                  expr_memo: expr_memo
                )
              end,
              else_statements: Array(stmt.else_statements).map do |inner|
                resolve_forward_statement(
                  inner,
                  value_map: value_map,
                  declared_names: declared_names,
                  memory_names: memory_names,
                  signal_memo: signal_memo,
                  expr_memo: expr_memo
                )
              end
            )
          else
            stmt
          end
        end

        # hw-flatten can wire independent lanes of two buses to each other.
        # Following every concat operand before applying the extract would
        # treat that legal routing as a cycle and leave unresolved SSA names.
        def project_concat_slice(expr, value_map, declared_names)
          base = expr.base
          if base.is_a?(IR::Signal) && !declared_names.include?(base.name.to_s)
            base = value_map["%#{base.name}"]
          end
          return unless base.is_a?(IR::Concat) && expr.width < base.width

          low = expr.range.begin
          high = low + expr.width
          offset = base.width
          parts = []
          base.parts.each do |part|
            top = offset
            offset -= part.width
            next if offset >= high
            break if top <= low

            start = [low - offset, 0].max
            stop = [high, top].min - offset
            parts << if start.zero? && stop == part.width
                       part
                     else
                       IR::Slice.new(base: part, range: (start..(stop - 1)), width: stop - start)
                     end
          end
          parts.length == 1 ? parts.first : IR::Concat.new(parts: parts, width: expr.width)
        end

        def resolve_forward_expr(expr, value_map:, declared_names:, memory_names:, signal_memo:, expr_memo:,
                                 visiting: Set.new)
          expr_key = expr.object_id
          return expr_memo[expr_key] if expr_memo.key?(expr_key)
          return expr if visiting.include?(expr_key)

          visiting << expr_key

          case expr
          when IR::Signal
            name = expr.name.to_s
            resolved = if declared_names.include?(name)
                         expr
                       else
                         key = "%#{name}"
                         candidate = value_map[key]
                         if !candidate || candidate.equal?(expr) || visiting.include?(key)
                           expr
                         elsif signal_memo.key?(key)
                           signal_memo[key]
                         else
                           visiting << key
                           resolved_signal = resolve_forward_expr(
                             candidate,
                             value_map: value_map,
                             declared_names: declared_names,
                             memory_names: memory_names,
                             signal_memo: signal_memo,
                             expr_memo: expr_memo,
                             visiting: visiting
                           )
                           visiting.delete(key)
                           signal_memo[key] = resolved_signal
                         end
                       end
          when IR::Literal
            resolved = expr
          when IR::UnaryOp
            resolved = IR::UnaryOp.new(
              op: expr.op,
              operand: resolve_forward_expr(
                expr.operand,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              width: expr.width
            )
          when IR::BinaryOp
            resolved = IR::BinaryOp.new(
              op: expr.op,
              left: resolve_forward_expr(
                expr.left,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              right: resolve_forward_expr(
                expr.right,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              width: expr.width
            )
          when IR::Mux
            resolved = IR::Mux.new(
              condition: resolve_forward_expr(
                expr.condition,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              when_true: resolve_forward_expr(
                expr.when_true,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              when_false: resolve_forward_expr(
                expr.when_false,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              width: expr.width
            )
          when IR::Slice
            projected = project_concat_slice(expr, value_map, declared_names)
            base = resolve_forward_expr(
              projected || expr.base,
              value_map: value_map,
              declared_names: declared_names,
              memory_names: memory_names,
              signal_memo: signal_memo,
              expr_memo: expr_memo,
              visiting: visiting
            )
            resolved = projected ? base : IR::Slice.new(base: base, range: expr.range, width: expr.width)
          when IR::Concat
            resolved = IR::Concat.new(
              parts: Array(expr.parts).map do |part|
                resolve_forward_expr(
                  part,
                  value_map: value_map,
                  declared_names: declared_names,
                  memory_names: memory_names,
                  signal_memo: signal_memo,
                  expr_memo: expr_memo,
                  visiting: visiting
                )
              end,
              width: expr.width
            )
          when IR::Resize
            resolved = IR::Resize.new(
              expr: resolve_forward_expr(
                expr.expr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              width: expr.width
            )
          when IR::Case
            resolved = IR::Case.new(
              selector: resolve_forward_expr(
                expr.selector,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              cases: Array(expr.cases).map do |key, value|
                [
                  key,
                  resolve_forward_expr(
                    value,
                    value_map: value_map,
                    declared_names: declared_names,
                    memory_names: memory_names,
                    signal_memo: signal_memo,
                    expr_memo: expr_memo,
                    visiting: visiting
                  )
                ]
              end.to_h,
              default: resolve_forward_expr(
                expr.default,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              width: expr.width
            )
          when ArrayForwardRef
            name = expr.name.to_s
            key = expr.token.to_s
            resolved =
              if declared_names.include?(name) || memory_names.include?(name)
                import_signal(name: name, width: expr.width)
              else
                candidate = value_map[key]
                if !candidate || candidate.equal?(expr) || visiting.include?(key)
                  expr
                elsif expr_memo.key?(key)
                  expr_memo[key]
                else
                  visiting << key
                  resolved_candidate = resolve_forward_expr(
                    candidate,
                    value_map: value_map,
                    declared_names: declared_names,
                    memory_names: memory_names,
                    signal_memo: signal_memo,
                    expr_memo: expr_memo,
                    visiting: visiting
                  )
                  visiting.delete(key)
                  expr_memo[key] = resolved_candidate
                end
              end
          when ArrayWriteCandidate
            resolved = ArrayWriteCandidate.new(
              base_value: resolve_forward_expr(
                expr.base_value,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              base_token: expr.base_token,
              base_name: expr.base_name,
              index_expr: resolve_forward_expr(
                expr.index_expr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              new_element: resolve_forward_expr(
                expr.new_element,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              length: expr.length,
              element_width: expr.element_width,
              enable_expr: expr.enable_expr && resolve_forward_expr(
                expr.enable_expr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              hold_token: expr.hold_token,
              hold_name: expr.hold_name
            )
          when ArrayValue
            resolved = ArrayValue.new(
              elements: Array(expr.elements).map do |element|
                resolve_forward_expr(
                  element,
                  value_map: value_map,
                  declared_names: declared_names,
                  memory_names: memory_names,
                  signal_memo: signal_memo,
                  expr_memo: expr_memo,
                  visiting: visiting
                )
              end,
              length: expr.length,
              element_width: expr.element_width
            )
          when DeferredArrayRead
            resolved_addr = resolve_forward_expr(
              expr.addr,
              value_map: value_map,
              declared_names: declared_names,
              memory_names: memory_names,
              signal_memo: signal_memo,
              expr_memo: expr_memo,
              visiting: visiting
            )
            base = value_map[expr.base_token]
            name = base.is_a?(ArrayForwardRef) ? base.name : expr.base_name
            if memory_names.include?(name.to_s)
              resolved = IR::MemoryRead.new(memory: name, addr: resolved_addr, width: expr.width)
              if base.is_a?(ArrayForwardRef) && base.valid_words
                resolved = read_valid_memory(base, resolved_addr, resolved)
              end
            else
              base_signal = import_signal(name: name, width: expr.length.to_i * expr.element_width.to_i)
              elements = Array.new(expr.length.to_i) do |idx|
                low = idx * expr.element_width.to_i
                IR::Slice.new(
                  base: base_signal,
                  range: (low..(low + expr.element_width.to_i - 1)),
                  width: expr.element_width.to_i
                )
              end
              resolved = select_array_element(
                elements: elements,
                index_expr: resolved_addr,
                element_width: expr.element_width.to_i
              )
            end
          when IR::MemoryRead
            resolved = IR::MemoryRead.new(
              memory: expr.memory,
              addr: resolve_forward_expr(
                expr.addr,
                value_map: value_map,
                declared_names: declared_names,
                memory_names: memory_names,
                signal_memo: signal_memo,
                expr_memo: expr_memo,
                visiting: visiting
              ),
              width: expr.width
            )
          else
            resolved = expr
          end

          expr_memo[expr_key] = resolved
          resolved
        rescue SystemStackError
          expr
        ensure
          visiting.delete(expr_key) if expr_key
        end

        def enforce_dependency_closure(modules:, module_spans:, diagnostics:, strict:, top:, extern_modules:)
          module_index = modules.each_with_object({}) { |mod, acc| acc[mod.name.to_s] = mod }
          imported_names = module_index.keys.to_set
          extern_names = Set.new(Array(extern_modules).map(&:to_s))

          roots = if top.to_s.strip.empty?
                    module_index.keys
                  else
                    [top.to_s]
                  end

          roots.each do |root|
            next if module_index.key?(root)

            diagnostics << Diagnostic.new(
              severity: :error,
              message: "Top module '#{root}' not found in CIRCT package",
              line: nil,
              column: nil,
              op: 'import.closure'
            )
          end

          roots.each do |root|
            next unless module_index.key?(root)

            reachable_module_names(root, module_index).each do |mod_name|
              mod = module_index[mod_name]
              Array(mod.instances).each do |inst|
                target = inst.module_name.to_s
                next if imported_names.include?(target)
                next if extern_names.include?(target)

                diagnostics << Diagnostic.new(
                  severity: strict ? :error : :warning,
                  message: "Unresolved instance target @#{target} referenced by @#{mod_name}",
                  line: module_spans[mod_name]&.dig(:start_line),
                  column: 1,
                  op: 'import.closure'
                )
              end
            end
          end
        end

        def reachable_module_names(root_name, module_index)
          seen = Set.new
          queue = [root_name.to_s]

          until queue.empty?
            current = queue.shift
            next if seen.include?(current)
            next unless module_index.key?(current)

            seen << current
            Array(module_index[current].instances).each do |inst|
              queue << inst.module_name.to_s
            end
          end

          seen.to_a
        end

        def normalize_instance_port_connections(modules)
          module_index = modules.each_with_object({}) { |mod, acc| acc[mod.name.to_s] = mod }

          modules.map do |mod|
            next mod if mod.instances.nil? || mod.instances.empty?

            changed = false
            normalized_instances = mod.instances.map do |inst|
              target_mod = module_index[inst.module_name.to_s]
              next inst unless target_mod

              exact_ports = {}
              downcase_ports = {}
              target_mod.ports.each do |port|
                port_name = port.name.to_s
                exact_ports[port_name] = port_name
                downcase_ports[port_name.downcase] ||= port_name
              end

              inst_changed = false
              normalized_connections = Array(inst.connections).map do |conn|
                original_name = conn.port_name.to_s
                normalized_name = exact_ports[original_name] || downcase_ports[original_name.downcase] || original_name
                inst_changed ||= normalized_name != original_name
                IR::PortConnection.new(
                  port_name: normalized_name,
                  signal: conn.signal,
                  direction: conn.direction,
                  width: conn.width
                )
              end

              unless inst_changed
                next inst
              end

              changed = true
              IR::Instance.new(
                name: inst.name,
                module_name: inst.module_name,
                connections: normalized_connections,
                parameters: inst.parameters || {}
              )
            end

            next mod unless changed

            IR::ModuleOp.new(
              name: mod.name,
              ports: mod.ports,
              nets: mod.nets,
              regs: mod.regs,
              assigns: mod.assigns,
              processes: mod.processes,
              instances: normalized_instances,
              memories: mod.memories,
              write_ports: mod.write_ports,
              sync_read_ports: mod.sync_read_ports,
              parameters: mod.parameters
            )
          end
        end

        def recover_memory_like_registers(modules)
          current = Array(modules)

          loop do
            changed = false
            current = current.map do |mod|
              reset_module_scoped_import_caches!
              next_mod, mod_changed = recover_memory_like_registers_in_module(mod)
              changed ||= mod_changed
              next_mod
            end
            break current unless changed
          end
        end

        def recover_packed_shadow_memory_aliases(modules)
          Array(modules).map do |mod|
            reset_module_scoped_import_caches!
            next_mod, = recover_packed_shadow_memory_aliases_in_module(mod)
            next_mod
          end
        end

        def recover_packed_shadow_memory_aliases_in_module(mod)
          memory_by_total_width = Array(mod.memories).group_by { |memory| memory.depth.to_i * memory.width.to_i }
          seqassigns_by_target = Hash.new { |hash, key| hash[key] = [] }

          Array(mod.processes).each do |process|
            collect_seqassign_statements(process.statements).each do |stmt|
              seqassigns_by_target[stmt.target.to_s] << { process: process, stmt: stmt }
            end
          end

          aliases = {}
          Array(mod.regs).each do |reg|
            target = reg.name.to_s
            next unless reg.width.to_i > 128

            seqassign_entries = seqassigns_by_target[target]
            next unless seqassign_entries.length == 1

            entry = seqassign_entries.first
            process = entry[:process]
            stmt = entry[:stmt]

            matching_memories = Array(memory_by_total_width[reg.width.to_i])
            next unless matching_memories.length == 1

            memory = matching_memories.first
            alias_info = {
              memory: memory.name.to_s,
              depth: memory.depth.to_i,
              element_width: memory.width.to_i,
              clock: process.clock.to_s
            }

            if self_hold_seqassign_statement?(stmt)
              aliases[target] = alias_info.merge(definition: :self_hold)
              next
            end

            next unless snapshot_shadow_seqassign_statement?(
              stmt,
              target_name: target,
              clock_name: process.clock.to_s,
              memory: memory.name.to_s,
              depth: memory.depth.to_i,
              element_width: memory.width.to_i
            )

            aliases[target] = alias_info.merge(definition: :snapshot_copy)
          end

          aliases.select! do |target, info|
            shadow_alias_safe_module_uses?(mod, aliases: { target => info })
          end
          return [mod, false] if aliases.empty?

          assigns = Array(mod.assigns).map do |assign|
            IR::Assign.new(
              target: assign.target,
              expr: simplify_expr(rewrite_shadow_alias_reads(assign.expr, aliases))
            )
          end

          processes = Array(mod.processes).map do |process|
            statements = rewrite_shadow_alias_statements(process.statements, aliases)
            next if statements.empty?

            process.with_statements(statements)
          end.compact

          [
            IR::ModuleOp.new(
              name: mod.name,
              ports: mod.ports,
              nets: mod.nets,
              regs: Array(mod.regs).reject { |reg| aliases.key?(reg.name.to_s) },
              assigns: assigns,
              processes: processes,
              instances: mod.instances,
              memories: mod.memories,
              write_ports: mod.write_ports,
              sync_read_ports: mod.sync_read_ports,
              parameters: mod.parameters
            ),
            true
          ]
        end

        def collect_seqassign_statements(statements, acc = [])
          Array(statements).each do |stmt|
            case stmt
            when IR::SeqAssign
              acc << stmt
            when IR::If
              collect_seqassign_statements(stmt.then_statements, acc)
              collect_seqassign_statements(stmt.else_statements, acc)
            end
          end
          acc
        end

        def self_hold_seqassign_statement?(stmt)
          return false unless stmt.is_a?(IR::SeqAssign)

          simplified = simplify_expr(stmt.expr)
          simplified.is_a?(IR::Signal) && simplified.name.to_s == stmt.target.to_s
        end

        def shadow_alias_definition_statement?(stmt, aliases)
          return false unless stmt.is_a?(IR::SeqAssign)

          info = aliases[stmt.target.to_s]
          return false unless info

          case info[:definition]
          when :self_hold
            self_hold_seqassign_statement?(stmt)
          when :snapshot_copy
            snapshot_shadow_seqassign_statement?(
              stmt,
              target_name: stmt.target.to_s,
              clock_name: info[:clock].to_s,
              memory: info[:memory].to_s,
              depth: info[:depth].to_i,
              element_width: info[:element_width].to_i
            )
          else
            false
          end
        end

        def snapshot_shadow_seqassign_statement?(stmt, target_name:, clock_name:, memory:, depth:, element_width:)
          return false unless stmt.is_a?(IR::SeqAssign)
          return false unless stmt.target.to_s == target_name.to_s

          snapshot = extract_snapshot_shadow_alias(
            target_name: target_name,
            expr: simplify_expr(stmt.expr),
            clock_name: clock_name
          )
          return false unless snapshot

          snapshot[:memory].to_s == memory.to_s &&
            snapshot[:depth].to_i == depth.to_i &&
            snapshot[:element_width].to_i == element_width.to_i
        end

        def extract_snapshot_shadow_alias(target_name:, expr:, clock_name:)
          expr = simplify_expr(expr)
          return nil unless expr.is_a?(IR::Mux)

          update_expr = nil

          if signal_ref_to_target?(expr.when_false, target_name)
            update_expr = expr.when_true
          elsif signal_ref_to_target?(expr.when_true, target_name)
            update_expr = expr.when_false
          else
            return nil
          end

          return nil unless clock_guard_expr?(expr.condition, clock_name)

          parts = Array(simplify_expr(update_expr).parts) if simplify_expr(update_expr).is_a?(IR::Concat)
          return nil if parts.nil? || parts.empty?

          element_width = parts.first.width.to_i
          return nil unless element_width.positive? && parts.all? { |part| part.width.to_i == element_width }

          memory = nil
          parts.each_with_index do |part, part_index|
            slot_index = parts.length - 1 - part_index
            part_memory = extract_snapshot_shadow_memory_part(
              part,
              slot_index: slot_index,
              element_width: element_width,
              clock_name: clock_name
            )
            return nil unless part_memory

            memory ||= part_memory
            return nil unless memory == part_memory
          end

          {
            memory: memory,
            depth: parts.length,
            element_width: element_width
          }
        end

        def extract_snapshot_shadow_memory_part(part, slot_index:, element_width:, clock_name:)
          part = simplify_expr(part)

          case part
          when IR::MemoryRead
            return nil unless part.width.to_i == element_width.to_i
            return nil unless part.addr.is_a?(IR::Literal)
            return nil unless part.addr.value.to_i == slot_index.to_i

            part.memory.to_s
          when IR::Mux
            return nil unless clock_guard_expr?(part.condition, clock_name)

            if literal_zero_expr?(part.when_false, width: element_width)
              extract_snapshot_shadow_memory_part(
                part.when_true,
                slot_index: slot_index,
                element_width: element_width,
                clock_name: clock_name
              )
            elsif literal_zero_expr?(part.when_true, width: element_width)
              extract_snapshot_shadow_memory_part(
                part.when_false,
                slot_index: slot_index,
                element_width: element_width,
                clock_name: clock_name
              )
            end
          end
        end

        def clock_guard_expr?(expr, clock_name)
          expr = simplify_expr(expr)

          case expr
          when IR::Signal
            expr.name.to_s == clock_name.to_s && expr.width.to_i == 1
          when IR::BinaryOp
            case expr.op.to_sym
            when :&
              (literal_one_expr?(expr.left) && clock_guard_expr?(expr.right, clock_name)) ||
                (literal_one_expr?(expr.right) && clock_guard_expr?(expr.left, clock_name))
            else
              false
            end
          when IR::Mux
            if literal_one_expr?(expr.when_true) && literal_zero_expr?(expr.when_false, width: 1)
              clock_guard_expr?(expr.condition, clock_name)
            elsif literal_zero_expr?(expr.when_true, width: 1) && literal_one_expr?(expr.when_false)
              false
            else
              false
            end
          else
            false
          end
        end

        def literal_zero_expr?(expr, width:)
          expr = simplify_expr(expr)
          expr.is_a?(IR::Literal) && expr.value.to_i.zero? && expr.width.to_i == width.to_i
        end

        def literal_one_expr?(expr)
          expr = simplify_expr(expr)
          expr.is_a?(IR::Literal) && expr.value.to_i == 1 && expr.width.to_i == 1
        end

        def shadow_alias_safe_module_uses?(mod, aliases:)
          Array(mod.assigns).all? { |assign| shadow_alias_safe_expr?(assign.expr, aliases) } &&
            Array(mod.processes).all? { |process| shadow_alias_safe_statements?(process.statements, aliases) } &&
            Array(mod.write_ports).all? do |write_port|
              shadow_alias_safe_expr?(write_port.addr, aliases) &&
                shadow_alias_safe_expr?(write_port.data, aliases) &&
                shadow_alias_safe_expr?(write_port.enable, aliases)
            end &&
            Array(mod.sync_read_ports).all? do |read_port|
              shadow_alias_safe_expr?(read_port.addr, aliases) &&
                shadow_alias_safe_expr?(read_port.enable, aliases)
            end &&
            Array(mod.instances).all? do |inst|
              Array(inst.connections).all? do |conn|
                !conn.signal.is_a?(IR::Expr) || shadow_alias_safe_expr?(conn.signal, aliases)
              end
            end
        end

        def shadow_alias_safe_statements?(statements, aliases)
          Array(statements).all? do |stmt|
            case stmt
            when IR::SeqAssign
              if aliases.key?(stmt.target.to_s) && shadow_alias_definition_statement?(stmt, aliases)
                true
              else
                shadow_alias_safe_expr?(stmt.expr, aliases)
              end
            when IR::If
              shadow_alias_safe_expr?(stmt.condition, aliases) &&
                shadow_alias_safe_statements?(stmt.then_statements, aliases) &&
                shadow_alias_safe_statements?(stmt.else_statements, aliases)
            else
              true
            end
          end
        end

        def shadow_alias_safe_expr?(expr, aliases)
          return true if expr.nil?

          if expr.is_a?(IR::Slice)
            slice_info = shadow_alias_slice_info(expr, aliases)
            return true if slice_info

            return false if expr.base.is_a?(IR::Signal) && aliases.key?(expr.base.name.to_s)

            return shadow_alias_safe_expr?(expr.base, aliases)
          end

          case expr
          when IR::Signal
            !aliases.key?(expr.name.to_s)
          when IR::Literal
            true
          when IR::UnaryOp
            shadow_alias_safe_expr?(expr.operand, aliases)
          when IR::BinaryOp
            shadow_alias_safe_expr?(expr.left, aliases) &&
              shadow_alias_safe_expr?(expr.right, aliases)
          when IR::Mux
            shadow_alias_safe_expr?(expr.condition, aliases) &&
              shadow_alias_safe_expr?(expr.when_true, aliases) &&
              shadow_alias_safe_expr?(expr.when_false, aliases)
          when IR::Concat
            Array(expr.parts).all? { |part| shadow_alias_safe_expr?(part, aliases) }
          when IR::Resize
            shadow_alias_safe_expr?(expr.expr, aliases)
          when IR::Case
            shadow_alias_safe_expr?(expr.selector, aliases) &&
              expr.cases.values.all? { |value| shadow_alias_safe_expr?(value, aliases) } &&
              shadow_alias_safe_expr?(expr.default, aliases)
          when IR::MemoryRead
            shadow_alias_safe_expr?(expr.addr, aliases)
          else
            true
          end
        end

        def shadow_alias_slice_info(expr, aliases)
          return nil unless expr.is_a?(IR::Slice)
          return nil unless expr.base.is_a?(IR::Signal)

          info = aliases[expr.base.name.to_s]
          return nil unless info

          range_begin = expr.range.begin.to_i
          range_end = expr.range.end.to_i
          range_end -= 1 if expr.range.exclude_end?
          low, high = [range_begin, range_end].minmax
          width = expr.width.to_i
          element_width = info[:element_width].to_i
          slot = low / element_width
          return nil unless slot >= 0 && slot < info[:depth].to_i
          return nil unless high / element_width == slot

          slot_low = low % element_width
          slot_high = high % element_width
          return nil unless width == (slot_high - slot_low + 1)

          info.merge(
            slot: slot,
            slot_begin: range_begin % element_width,
            slot_end: range_end % element_width,
            slot_low: slot_low,
            slot_high: slot_high,
            full_slot: slot_low.zero? && slot_high == element_width - 1
          )
        end

        def rewrite_shadow_alias_statements(statements, aliases)
          Array(statements).filter_map do |stmt|
            case stmt
            when IR::SeqAssign
              next if aliases.key?(stmt.target.to_s) && shadow_alias_definition_statement?(stmt, aliases)

              IR::SeqAssign.new(
                target: stmt.target,
                expr: simplify_expr(rewrite_shadow_alias_reads(stmt.expr, aliases))
              )
            when IR::If
              then_statements = rewrite_shadow_alias_statements(stmt.then_statements, aliases)
              else_statements = rewrite_shadow_alias_statements(stmt.else_statements, aliases)
              next if then_statements.empty? && else_statements.empty?

              IR::If.new(
                condition: simplify_expr(rewrite_shadow_alias_reads(stmt.condition, aliases)),
                then_statements: then_statements,
                else_statements: else_statements
              )
            else
              stmt
            end
          end
        end

        def rewrite_shadow_alias_reads(expr, aliases)
          return expr if expr.nil?

          if (info = shadow_alias_slice_info(expr, aliases))
            addr_width = [Math.log2(info[:depth].to_i).ceil, 1].max
            memory_read = IR::MemoryRead.new(
              memory: info[:memory],
              addr: IR::Literal.new(value: info[:slot], width: addr_width),
              width: info[:element_width]
            )
            return memory_read if info[:full_slot]

            return IR::Slice.new(
              base: memory_read,
              range: info[:slot_begin]..info[:slot_end],
              width: expr.width.to_i
            )
          end

          case expr
          when IR::UnaryOp
            IR::UnaryOp.new(
              op: expr.op,
              operand: rewrite_shadow_alias_reads(expr.operand, aliases),
              width: expr.width.to_i
            )
          when IR::BinaryOp
            IR::BinaryOp.new(
              op: expr.op,
              left: rewrite_shadow_alias_reads(expr.left, aliases),
              right: rewrite_shadow_alias_reads(expr.right, aliases),
              width: expr.width.to_i
            )
          when IR::Mux
            IR::Mux.new(
              condition: rewrite_shadow_alias_reads(expr.condition, aliases),
              when_true: rewrite_shadow_alias_reads(expr.when_true, aliases),
              when_false: rewrite_shadow_alias_reads(expr.when_false, aliases),
              width: expr.width.to_i
            )
          when IR::Concat
            IR::Concat.new(
              parts: Array(expr.parts).map { |part| rewrite_shadow_alias_reads(part, aliases) },
              width: expr.width.to_i
            )
          when IR::Slice
            IR::Slice.new(
              base: rewrite_shadow_alias_reads(expr.base, aliases),
              range: expr.range,
              width: expr.width.to_i
            )
          when IR::Resize
            IR::Resize.new(
              expr: rewrite_shadow_alias_reads(expr.expr, aliases),
              width: expr.width.to_i
            )
          when IR::Case
            IR::Case.new(
              selector: rewrite_shadow_alias_reads(expr.selector, aliases),
              cases: expr.cases.transform_values { |value| rewrite_shadow_alias_reads(value, aliases) },
              default: rewrite_shadow_alias_reads(expr.default, aliases),
              width: expr.width.to_i
            )
          when IR::MemoryRead
            IR::MemoryRead.new(
              memory: expr.memory,
              addr: rewrite_shadow_alias_reads(expr.addr, aliases),
              width: expr.width.to_i
            )
          else
            expr
          end
        end

        def recover_memory_like_registers_in_module(mod)
          recovered = {}
          remaining_processes = []

          Array(mod.processes).each do |process|
            remaining_statements = Array(process.statements)

            if process.clocked
              remaining_statements = Array(process.statements).each_with_object([]) do |stmt, acc|
                recovered_stmt = recover_memory_candidate_from_statement(stmt)
                if recovered_stmt
                  recovered[recovered_stmt[:target]] =
                    recovered_stmt[:candidate].merge(memory: recovered_stmt[:target], clock: process.clock.to_s)
                else
                  acc << stmt
                end
              end
            end

            next if remaining_statements.empty?

            remaining_processes << process.with_statements(remaining_statements)
          end

          return [mod, false] if recovered.empty?

          memories = Array(mod.memories).dup
          write_ports = Array(mod.write_ports).dup

          initial_values = mod.regs.to_h { |reg| [reg.name.to_s, reg.initial_value] }
          recovered.each_value do |info|
            memories << IR::Memory.new(
              name: info[:memory],
              depth: info[:depth],
              width: info[:element_width],
              initial_data: unpack_initial_words(initial_values[info[:memory].to_s], info[:depth], info[:element_width])
            )

            if info[:copy_from_memory]
              addr_width = [Math.log2(info[:depth]).ceil, 1].max
              info[:depth].times do |slot|
                addr = IR::Literal.new(value: slot, width: addr_width)
                write_ports << IR::MemoryWritePort.new(
                  memory: info[:memory],
                  clock: info[:clock],
                  addr: addr,
                  data: IR::MemoryRead.new(
                    memory: info[:copy_from_memory],
                    addr: addr,
                    width: info[:element_width]
                  ),
                  enable: info[:enable]
                )
              end
            else
              write_ports << IR::MemoryWritePort.new(
                memory: info[:memory],
                clock: info[:clock],
                addr: info[:addr],
                data: info[:data],
                enable: info[:enable]
              )
            end
          end

          # CIRCT expressions form a DAG. Preserve sharing across all reads in this module.
          memo = {}.compare_by_identity
          [
            IR::ModuleOp.new(
              name: mod.name,
              ports: mod.ports,
              nets: mod.nets,
              regs: Array(mod.regs).reject { |reg| recovered.key?(reg.name.to_s) },
              assigns: Array(mod.assigns).map do |assign|
                IR::Assign.new(
                  target: assign.target,
                  expr: simplify_expr(rewrite_memory_like_register_reads(assign.expr, recovered, memo))
                )
              end,
              processes: Array(remaining_processes).map do |process|
                process.with_statements(rewrite_memory_like_register_statements(process.statements, recovered, memo))
              end,
              instances: mod.instances,
              memories: memories,
              write_ports: write_ports,
              sync_read_ports: mod.sync_read_ports,
              parameters: mod.parameters
            ),
            true
          ]
        end

        def recover_memory_candidate_from_statement(stmt)
          case stmt
          when IR::SeqAssign
            expr = stmt.expr
            expr = simplify_expr(expr) if expr.width.to_i <= 4096
            candidate = extract_packed_vector_memory_write(stmt.target.to_s, expr)
            candidate ||= extract_packed_vector_memory_copy(stmt.target.to_s, expr)
            return nil unless candidate

            { target: stmt.target.to_s, candidate: candidate }
          when IR::If
            return nil unless Array(stmt.else_statements).empty?
            return nil unless Array(stmt.then_statements).length == 1

            recovered = recover_memory_candidate_from_statement(stmt.then_statements.first)
            return nil unless recovered

            recovered[:candidate] = recovered[:candidate].merge(
              enable: merge_array_enable(stmt.condition, recovered[:candidate][:enable])
            )
            recovered
          end
        end

        def extract_packed_vector_memory_write(target_name, expr)
          packed_write, write_enable_expr = extract_packed_vector_update(target_name, expr)
          return nil unless packed_write

          parts = Array(packed_write.parts)
          return nil if parts.empty?

          element_width = parts.first.width.to_i
          return nil unless element_width.positive? && parts.all? { |part| part.width.to_i == element_width }

          addr_expr = nil
          data_expr = nil

          parts.each_with_index do |part, part_index|
            slot_index = parts.length - 1 - part_index
            current = extract_packed_vector_memory_part(
              part,
              target_name: target_name,
              slot_index: slot_index,
              element_width: element_width
            )
            return nil unless current

            addr_expr ||= current[:addr]
            data_expr ||= current[:data]
            return nil unless fast_memory_expr_match?(addr_expr, current[:addr])
            return nil unless fast_memory_expr_match?(data_expr, current[:data])
          end

          {
            depth: parts.length,
            element_width: element_width,
            addr: ensure_expr_with_width(addr_expr, width: [addr_expr.width.to_i, 1].max),
            data: ensure_expr_with_width(data_expr, width: element_width),
            enable: ensure_expr_with_width(write_enable_expr, width: 1)
          }
        end

        def extract_packed_vector_memory_copy(target_name, expr)
          packed_write, write_enable_expr = extract_packed_vector_update(target_name, expr)
          return nil unless packed_write

          parts = Array(packed_write.parts)
          return nil if parts.empty?

          element_width = parts.first.width.to_i
          return nil unless element_width.positive? && parts.all? { |part| part.width.to_i == element_width }

          source_memory = nil

          parts.each_with_index do |part, part_index|
            slot_index = parts.length - 1 - part_index
            current = extract_packed_vector_memory_copy_part(
              part,
              target_name: target_name,
              slot_index: slot_index,
              element_width: element_width
            )
            return nil unless current

            source_memory ||= current[:memory]
            return nil unless source_memory == current[:memory]
          end

          {
            depth: parts.length,
            element_width: element_width,
            copy_from_memory: source_memory,
            enable: ensure_expr_with_width(write_enable_expr, width: 1)
          }
        end

        def extract_packed_vector_update(target_name, expr)
          extract_packed_vector_update_inner(
            target_name,
            expr,
            enable_expr: import_literal(value: 1, width: 1)
          )
        end

        def extract_packed_vector_update_inner(target_name, expr, enable_expr:)
          case expr
          when IR::Mux
            true_update =
              unless target_hold_expr?(expr.when_true, target_name)
                extract_packed_vector_update_inner(
                  target_name,
                  expr.when_true,
                  enable_expr: merge_array_enable(expr.condition, enable_expr)
                )
              end
            false_update =
              unless target_hold_expr?(expr.when_false, target_name)
                extract_packed_vector_update_inner(
                  target_name,
                  expr.when_false,
                  enable_expr: merge_array_enable(invert_boolean_expr(expr.condition), enable_expr)
                )
              end

            # Only a reference to the old register can serve as a hold.
            # A literal or another unrecognized branch can replace every
            # word (e.g. reset), which one conditional write cannot model.
            return nil unless true_update || target_hold_expr?(expr.when_true, target_name)
            return nil unless false_update || target_hold_expr?(expr.when_false, target_name)

            if true_update && false_update
              return nil unless fast_memory_expr_match?(true_update[0], false_update[0])

              return [
                true_update[0],
                combine_boolean_exprs(true_update[1], false_update[1], op: :|)
              ]
            end

            true_update || false_update
          when IR::Concat
            [expr, ensure_expr_with_width(enable_expr, width: 1)]
          end
        end

        def fast_memory_expr_match?(lhs, rhs)
          return true if lhs.equal?(rhs)
          return false if lhs.nil? || rhs.nil?
          return false unless lhs.class == rhs.class

          case lhs
          when IR::Signal
            lhs.name.to_s == rhs.name.to_s && lhs.width.to_i == rhs.width.to_i
          when IR::Literal
            lhs.value.to_i == rhs.value.to_i && lhs.width.to_i == rhs.width.to_i
          when IR::Slice
            lhs.range == rhs.range &&
              lhs.width.to_i == rhs.width.to_i &&
              fast_memory_expr_match?(lhs.base, rhs.base)
          when IR::Resize
            lhs.width.to_i == rhs.width.to_i &&
              fast_memory_expr_match?(lhs.expr, rhs.expr)
          when IR::MemoryRead
            lhs.memory.to_s == rhs.memory.to_s &&
              lhs.width.to_i == rhs.width.to_i &&
              fast_memory_expr_match?(lhs.addr, rhs.addr)
          else
            expr_equivalent?(lhs, rhs)
          end
        end

        def target_hold_expr?(expr, target_name)
          expr.nil? || signal_ref_to_target?(expr, target_name)
        end

        def extract_packed_vector_memory_part(part, target_name:, slot_index:, element_width:)
          case part
          when IR::Mux
            return nil unless slice_matches_packed_memory_slot?(part.when_false, target_name, slot_index, element_width)

            addr, literal = equality_selector_for_expr(part.condition)
            return nil unless literal == slot_index

            { addr: addr, data: part.when_true }
          when IR::Slice
            return nil unless slice_matches_packed_memory_slot?(part, target_name, slot_index, element_width)

            {
              addr: import_literal(value: slot_index, width: [Math.log2(slot_index + 1).ceil, 1].max),
              data: part
            }
          else
            nil
          end
        end

        def extract_packed_vector_memory_copy_part(part, target_name:, slot_index:, element_width:)
          leaf = extract_packed_vector_memory_copy_leaf(
            part,
            target_name: target_name,
            slot_index: slot_index,
            element_width: element_width
          )
          return nil unless leaf.is_a?(Hash)

          { memory: leaf[:memory] }
        end

        def extract_packed_vector_memory_copy_leaf(part, target_name:, slot_index:, element_width:)
          case part
          when IR::MemoryRead
            return nil unless part.width.to_i == element_width.to_i
            return nil unless part.addr.is_a?(IR::Literal)
            return nil unless part.addr.value.to_i == slot_index.to_i

            { memory: part.memory.to_s }
          when IR::Slice
            slice_matches_packed_memory_slot?(part, target_name, slot_index, element_width) ? :hold : nil
          when IR::Mux
            when_true = extract_packed_vector_memory_copy_leaf(
              part.when_true,
              target_name: target_name,
              slot_index: slot_index,
              element_width: element_width
            )
            when_false = extract_packed_vector_memory_copy_leaf(
              part.when_false,
              target_name: target_name,
              slot_index: slot_index,
              element_width: element_width
            )

            return when_false if when_true == :hold && when_false.is_a?(Hash)
            return when_true if when_false == :hold && when_true.is_a?(Hash)
            return when_true if when_true.is_a?(Hash) && when_false.is_a?(Hash) && when_true == when_false
          end
        end

        def equality_selector_for_expr(expr)
          return nil unless expr.is_a?(IR::BinaryOp) && expr.op.to_sym == :==

          if expr.left.is_a?(IR::Literal)
            [expr.right, expr.left.value.to_i]
          elsif expr.right.is_a?(IR::Literal)
            [expr.left, expr.right.value.to_i]
          end
        end

        def signal_ref_to_target?(expr, target_name)
          case expr
          when IR::Signal
            expr.name.to_s == target_name.to_s
          when ArrayForwardRef
            expr.name.to_s == target_name.to_s
          else
            false
          end
        end

        def slice_matches_packed_memory_slot?(expr, target_name, slot_index, element_width)
          return false unless expr.is_a?(IR::Slice)
          return false unless signal_ref_to_target?(expr.base, target_name)

          range_begin = expr.range.begin.to_i
          range_end = expr.range.end.to_i
          range_end -= 1 if expr.range.exclude_end?
          low, high = [range_begin, range_end].minmax
          low == slot_index.to_i * element_width.to_i &&
            high == low + element_width.to_i - 1 &&
            expr.width.to_i == element_width.to_i
        end

        def invert_boolean_expr(expr)
          IR::BinaryOp.new(
            op: :^,
            left: ensure_expr_with_width(expr, width: 1),
            right: IR::Literal.new(value: 1, width: 1),
            width: 1
          )
        end

        def rewrite_memory_like_register_statements(statements, recovered, memo)
          Array(statements).map do |stmt|
            case stmt
            when IR::SeqAssign
              IR::SeqAssign.new(
                target: stmt.target,
                expr: simplify_expr(rewrite_memory_like_register_reads(stmt.expr, recovered, memo))
              )
            when IR::If
              IR::If.new(
                condition: simplify_expr(rewrite_memory_like_register_reads(stmt.condition, recovered, memo)),
                then_statements: rewrite_memory_like_register_statements(stmt.then_statements, recovered, memo),
                else_statements: rewrite_memory_like_register_statements(stmt.else_statements, recovered, memo)
              )
            else
              stmt
            end
          end
        end

        def rewrite_memory_like_register_reads(expr, recovered, memo = {}.compare_by_identity)
          return expr if expr.nil?

          memo[expr] ||= rewrite_memory_like_register_read(expr, recovered, memo)
        end

        def rewrite_memory_like_register_read(expr, recovered, memo)
          if expr.is_a?(IR::Slice) && (info = recovered[expr.base.name.to_s] if expr.base.is_a?(IR::Signal))
            low = [expr.range.begin.to_i, (expr.range.exclude_end? ? expr.range.end.to_i - 1 : expr.range.end.to_i)].min
            slot_index = low / info[:element_width].to_i
            if slice_matches_packed_memory_slot?(expr, expr.base.name.to_s, slot_index, info[:element_width].to_i)
              return IR::MemoryRead.new(
                memory: expr.base.name.to_s,
                addr: IR::Literal.new(
                  value: slot_index,
                  width: [Math.log2(info[:depth]).ceil, 1].max
                ),
                width: info[:element_width].to_i
              )
            end
          end

          case expr
          when IR::UnaryOp
            IR::UnaryOp.new(
              op: expr.op,
              operand: rewrite_memory_like_register_reads(expr.operand, recovered, memo),
              width: expr.width.to_i
            )
          when IR::BinaryOp
            IR::BinaryOp.new(
              op: expr.op,
              left: rewrite_memory_like_register_reads(expr.left, recovered, memo),
              right: rewrite_memory_like_register_reads(expr.right, recovered, memo),
              width: expr.width.to_i
            )
          when IR::Mux
            IR::Mux.new(
              condition: rewrite_memory_like_register_reads(expr.condition, recovered, memo),
              when_true: rewrite_memory_like_register_reads(expr.when_true, recovered, memo),
              when_false: rewrite_memory_like_register_reads(expr.when_false, recovered, memo),
              width: expr.width.to_i
            )
          when IR::Concat
            IR::Concat.new(
              parts: Array(expr.parts).map { |part| rewrite_memory_like_register_reads(part, recovered, memo) },
              width: expr.width.to_i
            )
          when IR::Slice
            IR::Slice.new(
              base: rewrite_memory_like_register_reads(expr.base, recovered, memo),
              range: expr.range,
              width: expr.width.to_i
            )
          when IR::Resize
            IR::Resize.new(
              expr: rewrite_memory_like_register_reads(expr.expr, recovered, memo),
              width: expr.width.to_i
            )
          when IR::Case
            IR::Case.new(
              selector: rewrite_memory_like_register_reads(expr.selector, recovered, memo),
              cases: expr.cases.transform_values { |value| rewrite_memory_like_register_reads(value, recovered, memo) },
              default: rewrite_memory_like_register_reads(expr.default, recovered, memo),
              width: expr.width.to_i
            )
          else
            expr
          end
        end

        def simplify_expr(expr, assume_mux_condition_truth: true)
          return expr if expr.nil?

          cache = Thread.current[:rhdl_circt_import_simplify_expr_cache]
          active = Thread.current[:rhdl_circt_import_simplify_expr_active]
          cache_key = [expr.object_id, assume_mux_condition_truth]
          if cache && cache.key?(cache_key)
            return cache[cache_key]
          end
          if active && active[cache_key]
            return expr
          end

          active[cache_key] = true if active
          simplified =
            case expr
            when IR::UnaryOp
              operand = simplify_expr(expr.operand, assume_mux_condition_truth: assume_mux_condition_truth)
              IR::UnaryOp.new(op: expr.op, operand: operand, width: expr.width.to_i)
            when IR::BinaryOp
              left = simplify_expr(expr.left, assume_mux_condition_truth: assume_mux_condition_truth)
              right = simplify_expr(expr.right, assume_mux_condition_truth: assume_mux_condition_truth)
              fold_literal_binary_expr(left: left, right: right, op: expr.op.to_sym, width: expr.width.to_i) ||
                IR::BinaryOp.new(op: expr.op, left: left, right: right, width: expr.width.to_i)
            when IR::Mux
              condition = simplify_expr(expr.condition, assume_mux_condition_truth: assume_mux_condition_truth)
              when_true =
                if assume_mux_condition_truth
                  simplify_expr_when_condition_true(
                    simplify_expr(expr.when_true, assume_mux_condition_truth: assume_mux_condition_truth),
                    condition
                  )
                else
                  simplify_expr(expr.when_true, assume_mux_condition_truth: assume_mux_condition_truth)
                end
              when_false = simplify_expr(expr.when_false, assume_mux_condition_truth: assume_mux_condition_truth)
              if condition.is_a?(IR::Literal)
                condition.value.to_i.zero? ? when_false : when_true
              elsif expr_equivalent?(when_true, when_false)
                when_true
              else
                IR::Mux.new(
                  condition: condition,
                  when_true: when_true,
                  when_false: when_false,
                  width: expr.width.to_i
                )
              end
            when IR::Concat
              parts = Array(expr.parts).map do |part|
                simplify_expr(part, assume_mux_condition_truth: assume_mux_condition_truth)
              end
              fold_literal_concat(parts: parts, width: expr.width.to_i) ||
                IR::Concat.new(parts: parts, width: expr.width.to_i)
            when IR::Slice
              base = simplify_expr(expr.base, assume_mux_condition_truth: assume_mux_condition_truth)
              if base.is_a?(IR::Literal)
                range_end = expr.range.end.to_i
                range_end -= 1 if expr.range.exclude_end?
                low = [expr.range.begin.to_i, range_end].min
                mask = (1 << expr.width.to_i) - 1
                IR::Literal.new(value: ((base.value.to_i >> low) & mask), width: expr.width.to_i)
              else
                IR::Slice.new(base: base, range: expr.range, width: expr.width.to_i)
              end
            when IR::Resize
              inner = simplify_expr(expr.expr, assume_mux_condition_truth: assume_mux_condition_truth)
              IR::Resize.new(expr: inner, width: expr.width.to_i)
            when IR::Case
              IR::Case.new(
                selector: simplify_expr(expr.selector, assume_mux_condition_truth: assume_mux_condition_truth),
                cases: expr.cases.transform_values do |value|
                  simplify_expr(value, assume_mux_condition_truth: assume_mux_condition_truth)
                end,
                default: simplify_expr(expr.default, assume_mux_condition_truth: assume_mux_condition_truth),
                width: expr.width.to_i
              )
            when IR::MemoryRead
              IR::MemoryRead.new(
                memory: expr.memory,
                addr: simplify_expr(expr.addr, assume_mux_condition_truth: assume_mux_condition_truth),
                width: expr.width.to_i
              )
            else
              expr
            end
          if cache
            cache[cache_key] = simplified
            # An unconditional fold is already a fixed point. Reuse the
            # result when a loop carries it through another block argument.
            cache[[simplified.object_id, false]] = simplified unless assume_mux_condition_truth
          end
          simplified
        ensure
          active.delete(cache_key) if active
        end

        def simplify_expr_when_condition_true(expr, condition)
          simplified = expr
          return simplified if condition.nil?

          case simplified
          when IR::Mux
            branch_condition = simplified.condition
            branch_truth = condition_truth_value_under_assumption(branch_condition, condition)

            case branch_truth
            when true
              simplify_expr_when_condition_true(simplified.when_true, condition)
            when false
              simplify_expr_when_condition_true(simplified.when_false, condition)
            else
              IR::Mux.new(
                condition: branch_condition,
                when_true: simplify_expr_when_condition_true(simplified.when_true, condition),
                when_false: simplified.when_false,
                width: simplified.width.to_i
              )
            end
          when IR::BinaryOp
            branch_truth = condition_truth_value_under_assumption(simplified, condition)
            return import_literal(value: branch_truth ? 1 : 0, width: simplified.width.to_i) unless branch_truth.nil?

            simplified
          else
            simplified
          end
        end

        def condition_truth_value_under_assumption(expr, assumption)
          return true if expr_equivalent?(expr, assumption)

          expr_sig = equality_condition_signature(expr)
          assumption_sig = equality_condition_signature(assumption)
          return nil unless expr_sig && assumption_sig
          return nil unless expr_sig[:signal] == assumption_sig[:signal]

          expr_sig[:value] == assumption_sig[:value]
        end

        def equality_condition_signature(expr)
          return nil unless expr.is_a?(IR::BinaryOp)
          return nil unless %i[== eq].include?(expr.op.to_sym)

          if expr.left.is_a?(IR::Signal) && expr.right.is_a?(IR::Literal)
            return {
              signal: [expr.left.name.to_s, expr.left.width.to_i],
              value: [expr.right.value.to_i, expr.right.width.to_i]
            }
          end

          if expr.right.is_a?(IR::Signal) && expr.left.is_a?(IR::Literal)
            return {
              signal: [expr.right.name.to_s, expr.right.width.to_i],
              value: [expr.left.value.to_i, expr.left.width.to_i]
            }
          end

          nil
        end

        def fold_literal_concat(parts:, width:)
          simplified_parts = Array(parts)
          return nil unless simplified_parts.all? { |part| part.is_a?(IR::Literal) }

          value = 0
          simplified_parts.each do |part|
            part_width = part.width.to_i
            part_mask = (1 << part_width) - 1
            value = (value << part_width) | (part.value.to_i & part_mask)
          end
          import_literal(value: value, width: width)
        end

        def simplify_value(value, assume_mux_condition_truth: true)
          case value
          when IR::Expr
            simplify_expr(value, assume_mux_condition_truth: assume_mux_condition_truth)
          when ArrayWriteCandidate
            ArrayWriteCandidate.new(
              base_value: simplify_value(value.base_value, assume_mux_condition_truth: assume_mux_condition_truth),
              base_token: value.base_token,
              base_name: value.base_name,
              index_expr: simplify_expr(value.index_expr, assume_mux_condition_truth: assume_mux_condition_truth),
              new_element: simplify_expr(value.new_element, assume_mux_condition_truth: assume_mux_condition_truth),
              length: value.length,
              element_width: value.element_width,
              enable_expr: value.enable_expr ? simplify_expr(value.enable_expr, assume_mux_condition_truth: assume_mux_condition_truth) : nil,
              clear_expr: value.clear_expr,
              hold_token: value.hold_token,
              hold_name: value.hold_name
            )
          when ArrayValue
            # Preserve shared elements across loop iterations. An array clear
            # otherwise rebuilds every untouched slice on each indexed write.
            return value if value.length > IR::MAX_REGISTER_ARRAY_DEPTH

            ArrayValue.new(
              elements: Array(value.elements).map do |element|
                simplify_expr(element, assume_mux_condition_truth: assume_mux_condition_truth)
              end,
              length: value.length,
              element_width: value.element_width
            )
          else
            value
          end
        end

        def build_module_diagnostics(modules:, diagnostics:, module_spans:)
          by_module = modules.each_with_object({}) { |mod, acc| acc[mod.name.to_s] = [] }
          diagnostics.each do |diag|
            module_name = module_for_line(diag.line, module_spans)
            next unless module_name

            by_module[module_name] << diag
          end
          by_module
        end

        def module_for_line(line, module_spans)
          return nil unless line

          module_spans.each do |name, span|
            next if span.nil?
            start_line = span[:start_line].to_i
            end_line = span[:end_line].to_i
            return name if line >= start_line && line <= end_line
          end

          nil
        end
      end
    end
  end
end
