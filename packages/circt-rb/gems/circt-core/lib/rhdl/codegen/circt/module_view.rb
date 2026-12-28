# frozen_string_literal: true

require_relative 'ir'

module RHDL
  module Codegen
    module CIRCT
      # A structural view for schematics and the component explorer. This
      # representation describes individual scopes and never flattens,
      # normalizes or generates a simulator model.
      module ModuleView
        extend self

        JSON_I64_MIN = -(1 << 63)
        JSON_U64_MAX = (1 << 64) - 1

        def serialize_module(mod, expr_cache:, compact_exprs: false)
          compact_state = compact_exprs ? { cache: {}, exprs: [], repeat_key_cache: {} } : nil

          serialized = {
            name: mod.name.to_s,
            ports: mod.ports.map { |p| serialize_port(p) },
            nets: mod.nets.map { |n| { name: n.name.to_s, width: n.width.to_i } },
            regs: mod.regs.map do |r|
              {
                name: r.name.to_s,
                width: r.width.to_i,
                reset_value: serialize_runtime_integer(r.startup_value)
              }
            end,
            assigns: mod.assigns.map do |a|
              {
                target: a.target.to_s,
                expr: serialize_runtime_expr(a.expr, expr_cache: expr_cache, compact_state: compact_state)
              }
            end,
            processes: mod.processes.map do |p|
              serialize_process(p, expr_cache: expr_cache, compact_state: compact_state)
            end,
            instances: mod.instances.map do |i|
              serialize_instance(i, expr_cache: expr_cache, compact_state: compact_state)
            end,
            memories: mod.memories.map { |m| serialize_memory(m) },
            write_ports: mod.write_ports.map do |w|
              serialize_write_port(w, expr_cache: expr_cache, compact_state: compact_state)
            end,
            sync_read_ports: mod.sync_read_ports.map do |r|
              serialize_sync_read_port(r, expr_cache: expr_cache, compact_state: compact_state)
            end,
            parameters: mod.parameters || {}
          }

          serialized[:exprs] = compact_state[:exprs] unless compact_state.nil? || compact_state[:exprs].empty?
          serialized
        end

        def serialize_port(port)
          {
            name: port.name.to_s,
            direction: port.direction.to_s,
            width: port.width.to_i,
            default: serialize_runtime_integer(port.default)
          }
        end

        def serialize_process(process, expr_cache:, compact_state: nil)
          result = {
            name: process.name.to_s,
            clocked: !!process.clocked,
            clock: process.clock&.to_s,
            sensitivity_list: Array(process.sensitivity_list).map(&:to_s),
            statements: Array(process.statements).map do |s|
              serialize_stmt(s, expr_cache: expr_cache, compact_state: compact_state)
            end
          }
          # The data mux handles reset on a clock edge. Keep the control
          # separately for pulses that occur entirely between two edges.
          if process.reset && process.reset_kind == :async && !process.reset_values.empty?
            result[:async_reset] = {
              signal: process.reset.to_s,
              active_low: process.reset_active_low,
              values: process.reset_values.transform_values { |value| serialize_runtime_integer(value) }
            }
          end
          result
        end

        def serialize_stmt(stmt, expr_cache:, compact_state: nil)
          case stmt
          when IR::SeqAssign
            {
              kind: 'seq_assign',
              target: stmt.target.to_s,
              expr: serialize_runtime_expr(stmt.expr, expr_cache: expr_cache, compact_state: compact_state)
            }
          when IR::If
            {
              kind: 'if',
              condition: serialize_runtime_expr(stmt.condition, expr_cache: expr_cache, compact_state: compact_state),
              then_statements: Array(stmt.then_statements).map do |s|
                serialize_stmt(s, expr_cache: expr_cache, compact_state: compact_state)
              end,
              else_statements: Array(stmt.else_statements).map do |s|
                serialize_stmt(s, expr_cache: expr_cache, compact_state: compact_state)
              end
            }
          else
            {
              kind: 'unknown',
              class: stmt.class.to_s
            }
          end
        end

        def serialize_runtime_expr(expr, expr_cache:, compact_state: nil)
          if compact_state
            serialize_expr_compact(
              expr,
              cache: compact_state[:cache],
              exprs: compact_state[:exprs],
              repeat_key_cache: compact_state[:repeat_key_cache]
            )
          else
            serialize_expr(expr, cache: expr_cache)
          end
        end

        def serialize_expr(expr, cache:)
          return nil if expr.nil?

          key = expr.object_id
          return cache[key] if cache.key?(key)

          cache[key] = case expr
          when IR::Signal
            { kind: 'signal', name: expr.name.to_s, width: expr.width.to_i }
          when IR::Literal
            { kind: 'literal', value: serialize_runtime_integer(expr.value), width: expr.width.to_i }
          when IR::UnaryOp
            { kind: 'unary', op: expr.op.to_s, operand: serialize_expr(expr.operand, cache: cache), width: expr.width.to_i }
          when IR::BinaryOp
            {
              kind: 'binary',
              op: expr.op.to_s,
              left: serialize_expr(expr.left, cache: cache),
              right: serialize_expr(expr.right, cache: cache),
              width: expr.width.to_i
            }
          when IR::Mux
            {
              kind: 'mux',
              condition: serialize_expr(expr.condition, cache: cache),
              when_true: serialize_expr(expr.when_true, cache: cache),
              when_false: serialize_expr(expr.when_false, cache: cache),
              width: expr.width.to_i
            }
          when IR::Slice
            {
              kind: 'slice',
              base: serialize_expr(expr.base, cache: cache),
              range_begin: expr.range.begin,
              range_end: expr.range.end,
              width: expr.width.to_i
            }
          when IR::Concat
            {
              kind: 'concat',
              parts: expr.parts.map { |p| serialize_expr(p, cache: cache) },
              width: expr.width.to_i
            }
          when IR::Resize
            {
              kind: 'resize',
              expr: serialize_expr(expr.expr, cache: cache),
              width: expr.width.to_i
            }
          when IR::Case
            {
              kind: 'case',
              selector: serialize_expr(expr.selector, cache: cache),
              cases: expr.cases.transform_values { |v| serialize_expr(v, cache: cache) },
              default: expr.default ? serialize_expr(expr.default, cache: cache) : nil,
              width: expr.width.to_i
            }
          when IR::MemoryRead
            {
              kind: 'memory_read',
              memory: expr.memory.to_s,
              addr: serialize_expr(expr.addr, cache: cache),
              width: expr.width.to_i
            }
          else
            {
              kind: 'unknown',
              class: expr.class.to_s
            }
          end
        end

        def serialize_expr_compact(expr, cache:, exprs:, repeat_key_cache:, force_pool: false)
          return nil if expr.nil?

          key = [expr.object_id, force_pool]
          return cache[key] if cache.key?(key)
          structural_key = compact_structural_pool_key(expr, cache: repeat_key_cache)
          structural_cache_key = structural_key ? [:structural, structural_key] : nil
          return cache[structural_cache_key] if structural_cache_key && cache.key?(structural_cache_key)

          result = case expr
                   when IR::Signal
                     if force_pool
                       expr_id = exprs.length
                       ref = { kind: 'expr_ref', id: expr_id, width: expr.width.to_i }
                       cache[key] = ref
                       exprs << nil
                       exprs[expr_id] = serialize_expr_compact_node(
                         expr,
                         cache: cache,
                         exprs: exprs,
                         repeat_key_cache: repeat_key_cache
                       )
                       ref
                     else
                       cache[key] = { kind: 'signal', name: expr.name.to_s, width: expr.width.to_i }
                     end
                   when IR::Literal
                     if force_pool
                       expr_id = exprs.length
                       ref = { kind: 'expr_ref', id: expr_id, width: expr.width.to_i }
                       cache[key] = ref
                       exprs << nil
                       exprs[expr_id] = serialize_expr_compact_node(
                         expr,
                         cache: cache,
                         exprs: exprs,
                         repeat_key_cache: repeat_key_cache
                       )
                       ref
                     else
                       cache[key] = { kind: 'literal', value: serialize_runtime_integer(expr.value), width: expr.width.to_i }
                     end
                   else
                     expr_id = exprs.length
                     ref = { kind: 'expr_ref', id: expr_id, width: expr.width.to_i }
                     cache[key] = ref
                     # Reserve the index before recursing so nested children cannot shift
                     # the parent node away from the expr_ref id we just assigned.
                     exprs << nil
                     exprs[expr_id] = serialize_expr_compact_node(
                       expr,
                       cache: cache,
                       exprs: exprs,
                       repeat_key_cache: repeat_key_cache
                     )
                     ref
                   end
          cache[structural_cache_key] = result if structural_cache_key
          result
        end

        def serialize_expr_compact_node(expr, cache:, exprs:, repeat_key_cache:)
          case expr
          when IR::Signal
            { kind: 'signal', name: expr.name.to_s, width: expr.width.to_i }
          when IR::Literal
            { kind: 'literal', value: serialize_runtime_integer(expr.value), width: expr.width.to_i }
          when IR::UnaryOp
            {
              kind: 'unary',
              op: expr.op.to_s,
              operand: serialize_expr_compact(expr.operand, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              width: expr.width.to_i
            }
          when IR::BinaryOp
            {
              kind: 'binary',
              op: expr.op.to_s,
              left: serialize_expr_compact(expr.left, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              right: serialize_expr_compact(expr.right, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              width: expr.width.to_i
            }
          when IR::Mux
            {
              kind: 'mux',
              condition: serialize_expr_compact(expr.condition, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              when_true: serialize_expr_compact(expr.when_true, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              when_false: serialize_expr_compact(expr.when_false, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              width: expr.width.to_i
            }
          when IR::Slice
            {
              kind: 'slice',
              base: serialize_expr_compact(expr.base, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              range_begin: expr.range.begin,
              range_end: expr.range.end,
              width: expr.width.to_i
            }
          when IR::Concat
            repeated_part = repeated_compact_concat_part(expr.parts, cache: repeat_key_cache)
            {
              kind: 'concat',
              parts: if repeated_part
                       repeated_ref = serialize_expr_compact(
                         repeated_part,
                         cache: cache,
                         exprs: exprs,
                         repeat_key_cache: repeat_key_cache,
                         force_pool: true
                       )
                       Array.new(expr.parts.length) { repeated_ref.dup }
                     else
                       expr.parts.map do |part|
                         serialize_expr_compact(part, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache)
                       end
                     end,
              width: expr.width.to_i
            }
          when IR::Resize
            {
              kind: 'resize',
              expr: serialize_expr_compact(expr.expr, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              width: expr.width.to_i
            }
          when IR::Case
            {
              kind: 'case',
              selector: serialize_expr_compact(expr.selector, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              cases: expr.cases.transform_values do |value|
                serialize_expr_compact(value, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache)
              end,
              default: expr.default ? serialize_expr_compact(expr.default, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache) : nil,
              width: expr.width.to_i
            }
          when IR::MemoryRead
            {
              kind: 'memory_read',
              memory: expr.memory.to_s,
              addr: serialize_expr_compact(expr.addr, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache),
              width: expr.width.to_i
            }
          when IR::Signal, IR::Literal
            serialize_expr_compact(expr, cache: cache, exprs: exprs, repeat_key_cache: repeat_key_cache)
          else
            {
              kind: 'unknown',
              class: expr.class.to_s
            }
          end
        end

        def repeated_compact_concat_part(parts, cache:)
          first = Array(parts).first
          return nil if first.nil? || parts.length < 2

          first_key = compact_repeat_key(first, cache: cache)
          return nil unless parts.all? { |part| compact_repeat_key(part, cache: cache) == first_key }

          first
        end

        def compact_repeat_key(expr, cache:)
          return nil if expr.nil?

          key = expr.object_id
          return cache[key] if cache.key?(key)

          descriptor = case expr
                       when IR::Signal
                         [:signal, expr.name.to_s, expr.width.to_i]
                       when IR::Literal
                         [:literal, serialize_runtime_integer(expr.value), expr.width.to_i]
                       when IR::UnaryOp
                         [:unary, expr.op.to_s, compact_repeat_key(expr.operand, cache: cache), expr.width.to_i]
                       when IR::BinaryOp
                         [:binary, expr.op.to_s, compact_repeat_key(expr.left, cache: cache), compact_repeat_key(expr.right, cache: cache), expr.width.to_i]
                       when IR::Mux
                         [:mux, compact_repeat_key(expr.condition, cache: cache), compact_repeat_key(expr.when_true, cache: cache), compact_repeat_key(expr.when_false, cache: cache), expr.width.to_i]
                       when IR::Slice
                         [:slice, compact_repeat_key(expr.base, cache: cache), expr.range.begin, expr.range.end, expr.width.to_i]
                       when IR::Concat
                         [:concat, expr.parts.map { |part| compact_repeat_key(part, cache: cache) }, expr.width.to_i]
                       when IR::Resize
                         [:resize, compact_repeat_key(expr.expr, cache: cache), expr.width.to_i]
                       when IR::Case
                         [:case, compact_repeat_key(expr.selector, cache: cache), expr.cases.transform_values { |value| compact_repeat_key(value, cache: cache) }, compact_repeat_key(expr.default, cache: cache), expr.width.to_i]
                       when IR::MemoryRead
                         [:memory_read, expr.memory.to_s, compact_repeat_key(expr.addr, cache: cache), expr.width.to_i]
                       else
                         [:unknown, expr.class.to_s]
                       end
          # Intern exact structural identities bottom-up. Nested arrays would
          # recursively hash all descendants for each reference to a shared node.
          ids = cache[:structural_ids] ||= {}
          cache[key] = ids[descriptor] ||= ids.size
        end

        def compact_structural_pool_key(expr, cache:)
          case expr
          when IR::Slice, IR::Resize, IR::BinaryOp, IR::Mux
            compact_repeat_key(expr, cache: cache)
          else
            nil
          end
        end

        def serialize_runtime_integer(value)
          return nil if value.nil?

          normalized = if value.is_a?(Float) && value.finite? && value == value.truncate
                         value.to_i
                       else
                         value
                       end

          return normalized unless normalized.is_a?(Integer)

          if normalized.negative?
            normalized < JSON_I64_MIN ? normalized.to_s : normalized
          else
            normalized > JSON_U64_MAX ? normalized.to_s : normalized
          end
        end

        def serialize_instance(instance, expr_cache:, compact_state: nil)
          {
            name: instance.name.to_s,
            module_name: instance.module_name.to_s,
            parameters: instance.parameters || {},
            connections: instance.connections.map do |c|
              {
                port_name: c.port_name.to_s,
                signal: if c.signal.respond_to?(:width)
                          serialize_runtime_expr(c.signal, expr_cache: expr_cache, compact_state: compact_state)
                        else
                          c.signal.to_s
                        end,
                direction: c.direction.to_s
              }
            end
          }
        end

        def serialize_memory(memory)
          {
            name: memory.name.to_s,
            depth: memory.depth.to_i,
            width: memory.width.to_i,
            initial_data: Array(memory.initial_data).map { |word| serialize_runtime_integer(word) }
          }
        end

        def serialize_write_port(wp, expr_cache:, compact_state: nil)
          {
            memory: wp.memory.to_s,
            clock: wp.clock.to_s,
            addr: serialize_runtime_expr(wp.addr, expr_cache: expr_cache, compact_state: compact_state),
            data: serialize_runtime_expr(wp.data, expr_cache: expr_cache, compact_state: compact_state),
            enable: serialize_runtime_expr(wp.enable, expr_cache: expr_cache, compact_state: compact_state)
          }
        end

        def serialize_sync_read_port(rp, expr_cache:, compact_state: nil)
          {
            memory: rp.memory.to_s,
            clock: rp.clock.to_s,
            addr: serialize_runtime_expr(rp.addr, expr_cache: expr_cache, compact_state: compact_state),
            data: rp.data.to_s,
            enable: rp.enable ? serialize_runtime_expr(rp.enable, expr_cache: expr_cache, compact_state: compact_state) : nil
          }
        end
      end
    end
  end
end
