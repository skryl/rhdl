# frozen_string_literal: true

require 'set'

module RHDL
  module Codegen
    module CIRCT
      module MLIR
        module_function

        def generate(ir)
          case ir
          when IR::Package
            module_lookup = build_module_lookup(ir.modules)
            ir.modules.map { |mod| generate_module(mod, module_lookup: module_lookup) }.join("\n\n")
          when Array
            module_lookup = build_module_lookup(ir)
            ir.map { |mod| generate_module(mod, module_lookup: module_lookup) }.join("\n\n")
          else
            generate_module(ir)
          end
        end

        def generate_module(mod, module_lookup: nil, sources: nil, source_root: nil)
          emitter = ModuleEmitter.new(mod, module_lookup: module_lookup || {}, sources: sources, source_root: source_root)
          emitter.emit
        end

        def build_module_lookup(modules)
          modules.each_with_object({}) do |mod, map|
            key = mod.name.to_s
            map[key] = mod
            map[key.gsub(/[^A-Za-z0-9_]/, '_')] = mod
          end
        end

        class ModuleEmitter
          PROJECT_ROOT = File.expand_path('../../../..', __dir__).freeze

          def initialize(mod, module_lookup: {}, sources: nil, source_root: nil)
            @mod = mod
            @sources = sources
            @source_root = source_root
            @assign_origins = {}.compare_by_identity
            @state_origins = {}
            @module_lookup = module_lookup
            @lines = []
            @temp_idx = 0
            @values = {}
            @sanitized_cache = {}
            @value_widths = {}
            @literal_values = {}
            @instance_output_tokens = {}
            @clock_values = {}
            @presets = mod.regs.each_with_object({}) do |reg, values|
              next if reg.initial_value.nil?

              bits = reg.initial_value & ((1 << reg.width) - 1)
              values[reg.name.to_s] = " preset 0x#{bits.to_s(16)}"
            end
            @assigns_by_target = Hash.new { |h, k| h[k] = [] }
            @internal_assign_targets = Set.new
            @llhd_signal_tokens = {}
            @llhd_probe_tokens = {}
            @llhd_time_token = nil
            @memory_tokens = {}
            @memory_by_name = {}
            @used_memories = Set.new
            @async_memory_names = Set.new
            @resolving = Set.new
            @feedback_tokens = {}
            @expr_values = {}
            @active_exprs = Set.new
            seed_known_widths
            @processes = mod.processes + mod.sync_read_ports.map { |port| clocked_memory_read(port) }
          end

          def declaration
            header('hw.module.extern')
          end

          def emit
            build_assign_map
            build_memory_map
            reserve_instance_outputs
            @lines << "#{header('hw.module')} {"
            emit_memories
            emit_reg_processes
            emit_instances
            emit_instance_probes
            emit_internal_assign_drivers
            emit_memory_write_ports
            emit_async_memory_updates
            emit_output
            @lines << '}'
            @lines.join("\n")
          end

          private

          # A synchronous port samples the old word at the active clock edge.
          # Use the same register emission path as all other sequential logic.
          def clocked_memory_read(port)
            target = port.data.to_s
            width = find_width(target)
            expr = IR::MemoryRead.new(memory: port.memory, addr: port.addr, width: width)
            if port.enable
              prior = IR::Signal.new(name: target, width: width)
              expr = IR::Mux.new(condition: port.enable, when_true: expr, when_false: prior, width: width)
            end
            IR::Process.new(name: "#{target}_read", clocked: true, clock: port.clock,
                            statements: [IR::SeqAssign.new(target: target, expr: expr)])
          end

          def build_assign_map
            @assigns_by_target.clear
            @internal_assign_targets.clear

            @mod.assigns.each do |assign|
              target = assign.target.to_s
              @assigns_by_target[target] << assign.expr
              @assign_origins[assign.expr] = [target, assign.origin] if assign.origin
            end
          end

          def record_state_origins(statements)
            statements.each do |stmt|
              if stmt.is_a?(IR::If)
                record_state_origins(stmt.then_statements)
                record_state_origins(stmt.else_statements)
              elsif stmt.respond_to?(:origin) && stmt.origin
                @state_origins[stmt.target.to_s] = stmt.origin
              end
            end
          end

          def locate(target, origin)
            return unless origin

            path, line = origin
            return if path.to_s.empty? || line.to_i < 1

            # Generated packages can move between the local build cache and
            # a clean checkout. Hash the real file but embed its package path.
            file = if @source_root && path.start_with?("#{@source_root}/")
                     path.delete_prefix("#{@source_root}/")
                   elsif path.start_with?("#{PROJECT_ROOT}/")
                     path.delete_prefix("#{PROJECT_ROOT}/")
                   else
                     File.basename(path)
                   end
            return if file.match?(/[[:cntrl:]]/)

            if @sources && !@sources.key?(file) && File.file?(path)
              @sources[file] = Digest::SHA256.file(path).hexdigest
            end
            label = mlir_string("rhdl.#{sanitize(target)}")
            @lines[-1] = "#{@lines.last} loc(#{label}(#{mlir_string(file)}:#{line}:1))"
          end

          def build_memory_map
            @memory_by_name.clear
            @used_memories.clear
            @async_memory_names.clear
            @mod.memories.each do |memory|
              @memory_by_name[memory.name.to_s] = memory
            end

            # Typed import may connect an expression directly to a port.
            # Discover reads on every consumer before deciding which memories
            # can use an array and which need a multi-clock firmem.
            visited = Set.new
            @mod.write_ports.each do |port|
              @used_memories << port.memory.to_s
              collect_memory_reads([port.addr, port.enable, port.data], visited)
            end
            @mod.instances.each do |instance|
              instance.connections.each { |port| collect_memory_reads(port.signal, visited) }
            end
            @mod.assigns.each { |assign| collect_memory_reads(assign.expr, visited) }
            @processes.each { |process| collect_memory_reads(process.statements, visited) }

            # A single array register loses independent write clocks and is
            # expensive to lower for large RAMs. A zero-latency firmem retains
            # combinational reads and gives each write port its own clock.
            @mod.write_ports.group_by { |port| port.memory.to_s }.each do |name, ports|
              memory = @memory_by_name[name]
              next unless memory

              multiple_clocks = ports.map { |port| port.clock.to_s }.uniq.length > 1
              initialized = Array(memory.initial_data).any? { |word| !word.to_i.zero? }
              if multiple_clocks && initialized
                raise ArgumentError, "CIRCT cannot inline initial data for multi-clock memory #{name}"
              end

              # A firmem initializer references an external file. Retain the
              # full image inline for a self-contained compiled design.
              if multiple_clocks || (memory.depth > IR::MAX_REGISTER_ARRAY_DEPTH && !initialized)
                @async_memory_names.delete(name)
              end
            end
          end

          def header(kind)
            ports = @mod.ports.map do |port|
              direction = port.direction.to_s == 'out' ? 'out' : 'in'
              name = direction == 'out' ? sanitize(port.name) : "%#{sanitize(port.name)}"
              "#{direction} #{name}: #{iwidth(port.width)}"
            end
            module_params = module_params_suffix(@mod.parameters || {})
            "#{kind} @#{sanitize(@mod.name)}#{module_params}(#{ports.join(', ')})"
          end

          def seed_known_widths
            @signal_widths = {}
            @register_names = @mod.regs.map { |reg| reg.name.to_s }.to_set
            @port_directions = @mod.ports.to_h { |port| [port.name.to_s, port.direction.to_s] }
            [@mod.ports, @mod.regs, @mod.nets].each do |signals|
              signals.each do |signal|
                name = signal.name.to_s
                @signal_widths[name] ||= signal.width
                @value_widths[sanitize(name)] = signal.width.to_i
              end
            end
          end

          def emit_reg_processes
            shared_reg_tokens = preseed_clocked_reg_tokens
            @processes.each do |process|
              next unless process.clocked

              clock_name = process.clock ? process.clock.to_s : 'clk'
              clock_value = resolve_clock(clock_name)
              emit_seq_statements(process, clock_value, shared_reg_tokens)
            end
          end

          def preseed_clocked_reg_tokens
            reg_tokens = {}

            @processes.each do |process|
              next unless process.clocked

              record_state_origins(process.statements)
              collect_seq_targets(Array(process.statements)).each do |target|
                next if reg_tokens.key?(target)

                width = find_width(target)
                reg_tokens[target] = register_token(target, width)
                @values[target.to_s] = reg_tokens[target]
              end
            end

            reg_tokens
          end

          def collect_seq_targets(statements, acc = [])
            Array(statements).each do |stmt|
              case stmt
              when IR::SeqAssign
                target = stmt.target.to_s
                acc << target unless acc.include?(target)
              when IR::If
                collect_seq_targets(stmt.then_statements, acc)
                collect_seq_targets(stmt.else_statements, acc)
              end
            end

            acc
          end

          def emit_instances
            @mod.instances.each do |instance|
              emit_instance(instance)
            end
          end

          def emit_memories
            @mod.memories.each do |memory|
              next unless @used_memories.include?(memory.name.to_s)

              if async_memory?(memory.name)
                if memory_write_ports(memory.name).empty?
                  @memory_tokens[memory.name.to_s] = emit_async_memory_initial_value(memory)
                end
                next
              end

              token = memory_token(memory.name.to_s)
              @lines << "  #{token} = seq.firmem 0, 1, undefined, port_order : <#{memory.depth} x #{memory.width}>"
            end
          end

          def emit_memory_write_ports
            @mod.write_ports.each do |write_port|
              memory_name = write_port.memory.to_s
              memory = @memory_by_name[memory_name]
              next unless memory
              next if async_memory?(memory_name)

              mem_token = memory_token(memory_name)
              addr_width = memory_addr_width(memory.depth)

              addr_raw = emit_expr(write_port.addr)
              addr_raw_width = write_port.addr.respond_to?(:width) ? write_port.addr.width : find_value_width(addr_raw)
              addr_value = resize_value(addr_raw, addr_raw_width, addr_width)

              data_raw = emit_expr(write_port.data)
              data_raw_width = write_port.data.respond_to?(:width) ? write_port.data.width : find_value_width(data_raw)
              data_value = resize_value(data_raw, data_raw_width, memory.width)

              enable_raw = emit_expr(write_port.enable)
              enable_raw_width = write_port.enable.respond_to?(:width) ? write_port.enable.width : find_value_width(enable_raw)
              enable_value = resize_value(enable_raw, enable_raw_width, 1)

              clock_name = write_port.clock.to_s
              clock_value = resolve_clock(clock_name.empty? ? default_memory_clock(memory_name) : clock_name)

              @lines << "  seq.firmem.write_port #{mem_token}[#{addr_value}] = #{data_value}, " \
                        "clock #{clock_value} enable #{enable_value} : <#{memory.depth} x #{memory.width}>"
            end
          end

          def emit_async_memory_updates
            @mod.memories.each do |memory|
              next unless async_memory?(memory.name)

              write_ports = memory_write_ports(memory.name)
              next if write_ports.empty?

              mem_token = memory_token(memory.name.to_s)
              array_type = hw_array_type(memory.depth, memory.width)
              current_value = mem_token

              write_ports.each do |write_port|
                addr_width = memory_addr_width(memory.depth)

                addr_raw = emit_expr(write_port.addr)
                addr_raw_width = write_port.addr.respond_to?(:width) ? write_port.addr.width : find_value_width(addr_raw)
                addr_value = resize_value(addr_raw, addr_raw_width, addr_width)

                data_raw = emit_expr(write_port.data)
                data_raw_width = write_port.data.respond_to?(:width) ? write_port.data.width : find_value_width(data_raw)
                data_value = resize_value(data_raw, data_raw_width, memory.width)

                injected_value = fresh_token('mem_inject')
                @lines << "  #{injected_value} = hw.array_inject #{current_value}[#{addr_value}], #{data_value} : #{array_type}, #{iwidth(addr_width)}"

                enable_raw = emit_expr(write_port.enable)
                enable_raw_width = write_port.enable.respond_to?(:width) ? write_port.enable.width : find_value_width(enable_raw)
                enable_value = resize_value(enable_raw, enable_raw_width, 1)

                next_value = fresh_token('mem_next')
                @lines << "  #{next_value} = comb.mux #{enable_value}, #{injected_value}, #{current_value} : #{array_type}"
                current_value = next_value
              end

              clock_name = default_memory_clock(memory.name.to_s)
              clock_value = resolve_clock(clock_name)
              image = memory_image(memory)
              preset = image ? " preset #{image}" : ''
              @lines << "  #{mem_token} = seq.firreg #{current_value} clock #{clock_value}#{preset} : #{array_type}"
            end
          end

          def emit_instance(instance)
            conn_by_port = instance.connections.each_with_object({}) do |conn, map|
              map[conn.port_name.to_s] = conn
            end
            target_mod = resolve_instance_module(instance.module_name)

            if target_mod
              input_ports = target_mod.ports.select { |p| p.direction.to_s != 'out' }
              output_ports = target_mod.ports.select { |p| p.direction.to_s == 'out' }

              input_entries = input_ports.map do |port|
                conn = conn_by_port[port.name.to_s]
                source_width = conn ? connection_width(conn) : port.width
                value = if conn
                          raw = connection_value(conn, source_width)
                          resize_value(raw, source_width, port.width)
                        else
                          emit_const(port.default || 0, port.width)
                        end
                "#{sanitize(port.name)}: #{value}: #{iwidth(port.width)}"
              end

              output_entries = output_ports.map do |port|
                "#{sanitize(port.name)}: #{iwidth(port.width)}"
              end

              lhs = output_ports.map do |port|
                conn = conn_by_port[port.name.to_s]
                ssa = if conn
                        instance_output_token(conn.signal.to_s, port.width)
                      else
                        fresh(port.width)
                      end
                if conn
                  @values[conn.signal.to_s] = ssa
                end
                ssa
              end
            else
              input_conns = instance.connections.select { |c| c.direction.to_s != 'out' }
              output_conns = instance.connections.select { |c| c.direction.to_s == 'out' }

              input_entries = input_conns.map do |conn|
                width = connection_width(conn)
                value = connection_value(conn, width)
                "#{sanitize(conn.port_name)}: #{value}: #{iwidth(width)}"
              end

              output_entries = output_conns.map do |conn|
                width = connection_width(conn)
                "#{sanitize(conn.port_name)}: #{iwidth(width)}"
              end

              lhs = output_conns.map do |conn|
                width = connection_width(conn)
                ssa = instance_output_token(conn.signal.to_s, width)
                @values[conn.signal.to_s] = ssa
                ssa
              end
            end

            line = +'  '
            line << "#{lhs.join(', ')} = " unless lhs.empty?
            line << 'hw.instance '
            line << mlir_string(instance.name)
            line << " @#{sanitize(instance.module_name)}#{instance_params_suffix(instance.parameters || {}, module_parameters: (target_mod&.parameters || {}))}"
            line << "(#{input_entries.join(', ')})"
            line << " -> (#{output_entries.join(', ')})"
            @lines << line
          end

          # Bytecode has no SSA spellings. Use HW's named wire operation for
          # observable, same-width aliases of an instance result, including
          # fanout to several local nets. A child's own port is already named.
          def emit_instance_probes
            return if @instance_output_tokens.empty?

            names = @mod.ports.map { |port| port.name.to_s }.to_set
            scopes = @mod.instances.map { |inst| inst.name.to_s }.to_set
            aliases = @instance_output_tokens.dup
            @assigns_by_target.each do |target, exprs|
              next unless exprs.one? && exprs.first.is_a?(IR::Signal)
              token = @instance_output_tokens[exprs.first.name.to_s]
              aliases[target] = token if token && find_width(target) == find_value_width(token)
            end
            aliases.each do |name, token|
              next if names.include?(name)
              next if name.include?('__') && scopes.include?(name.rpartition('__').first)

              width = find_value_width(token)
              wire = fresh(width)
              @lines << "  #{wire} = hw.wire #{token} name #{mlir_string(name)} : #{iwidth(width)}"
              @values[name] = wire
            end
          end

          def resolve_instance_module(module_name)
            key = module_name.to_s
            @module_lookup[key] || @module_lookup[sanitize(key)]
          end

          # A connection may reference an instance appearing later in the module.
          # Reserve its result up front in the same SSA namespace as user signals.
          def reserve_instance_outputs
            @mod.instances.each do |instance|
              instance.connections.each do |conn|
                next unless conn.direction.to_s == 'out'
                next if conn.signal.to_s.empty?

                instance_output_token(conn.signal, connection_width(conn))
              end
            end
          end

          def instance_output_token(signal_name, width)
            key = signal_name.to_s
            width = [width.to_i, 1].max
            @instance_output_tokens[key] ||= named_token("#{sanitize(key)}_#{width}", width)
          end

          def emit_seq_statements(process, clock_value, shared_reg_tokens)
            reset = process.reset
            reset_values = process.reset_values
            seq_state = {}
            target_order = []
            lower_seq_statements(
              Array(process.statements),
              seq_state: seq_state,
              target_order: target_order
            )

            reg_tokens = {}
            target_order.each do |target|
              next unless seq_state.key?(target)
              width = find_width(target)
              reg_tokens[target] = shared_reg_tokens[target] || fresh(width)
              # Make current-cycle register values available while emitting next-state logic.
              @values[target.to_s] = reg_tokens[target]
            end

            # Resolve the register reset signal once if present.
            reset_signal = reset ? resolve_signal(reset.to_s, 1) : nil
            if reset_signal && process.reset_active_low
              true_const = emit_const(1, 1)
              reset_signal = emit_comb('xor', reset_signal, true_const, 1)
            end

            target_order.each do |target|
              next unless seq_state.key?(target)
              expr = seq_state[target]
              width = find_width(target)
              has_reset = reset_signal && reset_values&.key?(target)
              if has_reset && expr.is_a?(IR::Mux) && expr.width == width
                expr = expr.without_reset_guard(
                  reset_name: reset, active_low: process.reset_active_low, reset_value: reset_values[target]
                )
              end
              input_raw = emit_expr(expr)
              input_raw_width = expr.respond_to?(:width) ? expr.width : find_value_width(input_raw)
              input_value = resize_value(input_raw, input_raw_width, width)
              reg = reg_tokens[target] || fresh(width)
              preset = @presets[target.to_s]

              if has_reset
                reset_val = reset_values[target].to_i
                reset_const = emit_const(reset_val, width)
                @lines << "  #{reg} = seq.firreg #{input_value} clock #{clock_value} reset #{process.reset_kind} #{reset_signal}, #{reset_const}#{preset} : #{iwidth(width)}"
              else
                # Use seq.firreg (not seq.compreg) to preserve register semantics.
                # seq.compreg with clock-as-data mux patterns gets aggressively
                # constant-folded by arcilator, breaking async reset behavior.
                @lines << "  #{reg} = seq.firreg #{input_value} clock #{clock_value}#{preset} : #{iwidth(width)}"
              end
              locate(target, @state_origins[target.to_s])
              @values[target.to_s] = reg
            end
          end

          # Detect and unwrap the clock-gated compreg pattern produced by
          # circt-verilog when lowering `always @(posedge clk or negedge rst)`:
          #
          #   Mux(cond=Mux(CLK, enable, 0), when_true=WRITE_VAL, when_false=SELF)
          #
          # The enable contains the correct FSM values (including non-zero assignments
          # like cpx_ready<=1 in WAKEUP state). The outer mux incorrectly uses a
          # constant as WRITE_VAL instead of the FSM-computed value.
          #
          # Returns the unwrapped inner expression (the enable branch which contains
          # the correct FSM logic), or nil if the pattern doesn't match.
          # Detect and unwrap the clock-gated async reset pattern:
          #   Mux(cond=Mux(CLK, Mux(!RST, 1, FSM_enable), 0), 0, SELF)
          #
          # Returns a hash with :data_expr (FSM value), :reset_signal, :reset_value
          # for emission as seq.firreg with async reset, or nil if no match.
          def unwrap_clock_gated_compreg(expr, reg_name, clock_name)
            return nil unless expr.is_a?(IR::Mux)

            # Outer: Mux(clock_gate, write_val, self)
            return nil unless expr.when_false.is_a?(IR::Signal) &&
                              expr.when_false.name.to_s == reg_name.to_s

            # Clock gate: Mux(CLK, enable_with_reset, 0)
            cond = expr.condition
            return nil unless cond.is_a?(IR::Mux)
            return nil unless cond.when_false.is_a?(IR::Literal) && cond.when_false.value.to_i == 0
            return nil unless cond.condition.is_a?(IR::Signal) &&
                              cond.condition.name.to_s == clock_name.to_s

            enable_with_reset = cond.when_true

            # Try to split enable_with_reset into: Mux(reset_cond, 1, FSM_value)
            # Where reset_cond is typically (!rstn) or (rstn ^ 1)
            reset_signal = nil
            reset_active_high = false
            fsm_value = enable_with_reset

            if enable_with_reset.is_a?(IR::Mux) &&
               enable_with_reset.when_true.is_a?(IR::Literal) &&
               enable_with_reset.when_true.value.to_i == 1
              # Mux(reset_cond, 1, FSM_cascade)
              reset_cond = enable_with_reset.condition
              if reset_cond.is_a?(IR::BinaryOp) && reset_cond.op == :^ &&
                 reset_cond.right.is_a?(IR::Literal) && reset_cond.right.value.to_i == 1
                # Condition is (rstn ^ 1) = !rstn → active-high reset
                reset_signal = reset_cond.left
                reset_active_high = true
              elsif reset_cond.is_a?(IR::Signal)
                reset_signal = reset_cond
                reset_active_high = true
              end
              fsm_value = enable_with_reset.when_false if reset_signal
            end

            # The FSM value: when enable is active AND not reset, this is the
            # value being written. The write_val from the broken outer mux is 0,
            # but the FSM cascade in the enable contains the correct values.
            # Build: Mux(fsm_enable, fsm_value_as_data, self)
            # where fsm_value IS the enable (1 when the state enables writing).
            data_expr = IR::Mux.new(
              condition: fsm_value,
              when_true: fsm_value,
              when_false: expr.when_false,
              width: expr.width
            )

            {
              data_expr: data_expr,
              reset_signal: reset_signal,
              reset_active_high: reset_active_high,
              reset_value: 0  # async reset always clears to 0 in this pattern
            }
          end

          def lower_seq_statements(statements, seq_state:, target_order:)
            touched = Set.new

            Array(statements).each do |stmt|
              case stmt
              when IR::SeqAssign
                target = stmt.target.to_s
                seq_state[target] = stmt.expr
                target_order << target unless target_order.include?(target)
                touched << target
              when IR::If
                then_state = seq_state.dup
                else_state = seq_state.dup

                then_touched = lower_seq_statements(
                  stmt.then_statements,
                  seq_state: then_state,
                  target_order: target_order
                )
                else_touched = lower_seq_statements(
                  stmt.else_statements,
                  seq_state: else_state,
                  target_order: target_order
                )

                branch_targets = (then_touched + else_touched).uniq
                branch_targets.each do |target|
                  width = then_state[target]&.width || else_state[target]&.width || seq_state[target]&.width || find_width(target)
                  prior = seq_state[target] || IR::Signal.new(name: target, width: width)
                  when_true = then_state[target] || prior
                  when_false = else_state[target] || prior

                  seq_state[target] = IR::Mux.new(
                    condition: stmt.condition,
                    when_true: when_true,
                    when_false: when_false,
                    width: width
                  )
                  target_order << target unless target_order.include?(target)
                  touched << target
                end
              end
            end

            touched.to_a
          end

          def emit_output
            outputs = @mod.ports.select { |p| p.direction.to_s == 'out' }
            if outputs.empty?
              @lines << '  hw.output'
              return
            end

            values = outputs.map do |port|
              raw = resolve_signal(port.name.to_s, port.width)
              raw_width = find_value_width(raw)
              resize_value(raw, raw_width, port.width)
            end
            types = outputs.map { |port| iwidth(port.width) }
            @lines << "  hw.output #{values.join(', ')} : #{types.join(', ')}"
          end

          def emit_internal_assign_drivers
            @mod.assigns.each do |assign|
              target = assign.target.to_s
              next unless @internal_assign_targets.include?(target)
              next if output_self_assign?(assign, target)

              width = find_width(target)
              signal_token = ensure_llhd_signal(target, width)
              time_token = ensure_llhd_time_token

              @resolving << target
              expr_value = emit_expr(assign.expr)
              @resolving.delete(target)
              @lines << "  llhd.drv #{signal_token}, #{expr_value} after #{time_token} : #{iwidth(width)}"
            end
          end

          def emit_memory_read(expr)
            memory_name = expr.memory.to_s
            memory = @memory_by_name[memory_name]
            return emit_zero(expr.width) unless memory

            mem_token = memory_token(memory_name)
            addr_width = memory_addr_width(memory.depth)
            addr_raw = emit_expr(expr.addr)
            addr_raw_width = expr.addr.respond_to?(:width) ? expr.addr.width : find_value_width(addr_raw)
            addr_value = resize_value(addr_raw, addr_raw_width, addr_width)

            if async_memory?(memory_name)
              read_value = fresh(memory.width)
              @lines << "  #{read_value} = hw.array_get #{mem_token}[#{addr_value}] : #{hw_array_type(memory.depth, memory.width)}, #{iwidth(addr_width)}"
              return resize_value(read_value, memory.width, expr.width)
            end

            clock_name = preferred_memory_read_clock(memory_name, expr.addr)
            clock_value = resolve_clock(clock_name)
            read_value = fresh(memory.width)
            @lines << "  #{read_value} = seq.firmem.read_port #{mem_token}[#{addr_value}], " \
                      "clock #{clock_value} : <#{memory.depth} x #{memory.width}>"
            resize_value(read_value, memory.width, expr.width)
          end

          def collect_memory_reads(node, visited = Set.new)
            return if node.nil?

            case node
            when Array
              node.each { |child| collect_memory_reads(child, visited) }
              return
            end

            return unless node.respond_to?(:instance_variables)

            node_id = node.object_id
            return if visited.include?(node_id)

            visited << node_id

            if node.is_a?(IR::MemoryRead)
              @used_memories << node.memory.to_s
              @async_memory_names << node.memory.to_s
              return collect_memory_reads(node.addr, visited)
            end

            node.instance_variables.each do |ivar|
              collect_memory_reads(node.instance_variable_get(ivar), visited)
            end
          end

          def memory_token(name)
            key = name.to_s
            @memory_tokens[key] ||= "%#{sanitize(key)}"
          end

          def async_memory?(name)
            @async_memory_names.include?(name.to_s)
          end

          def memory_write_ports(name)
            @mod.write_ports.select { |port| port.memory.to_s == name.to_s }
          end

          def hw_array_type(depth, width)
            "!hw.array<#{depth.to_i}x#{iwidth(width)}>"
          end

          def memory_image(memory)
            words = Array(memory.initial_data).first(memory.depth)
            return if words.all? { |word| word.to_i.zero? }

            # The least significant bits hold element zero, including for
            # non-byte-aligned words. Use hex to avoid huge decimal literals.
            mask = (1 << memory.width) - 1
            bits = words.reverse_each.map { |word| (word.to_i & mask).to_s(2).rjust(memory.width, '0') }.join
            "0x#{bits.to_i(2).to_s(16)}"
          end

          def emit_async_memory_initial_value(memory)
            # A single constant and bitcast avoid SystemVerilog assignment
            # patterns that Icarus cannot elaborate for packed ROM arrays.
            total_width = memory.depth * memory.width
            bits = fresh(total_width)
            array_value = memory_token(memory.name)
            @lines << "  #{bits} = hw.constant #{memory_image(memory) || 0} : #{iwidth(total_width)}"
            @lines << "  #{array_value} = hw.bitcast #{bits} {rhdl.memory = #{mlir_string(memory.name)}} : " \
                      "(#{iwidth(total_width)}) -> #{hw_array_type(memory.depth, memory.width)}"
            array_value
          end

          def memory_addr_width(depth)
            value = depth.to_i
            return 1 if value <= 1

            Math.log2(value).ceil
          end

          def default_memory_clock(memory_name)
            write_port = @mod.write_ports.find { |port| port.memory.to_s == memory_name.to_s }
            clock = write_port&.clock.to_s
            return clock unless clock.nil? || clock.empty?

            clocked_process = @processes.find(&:clocked)
            process_clock = clocked_process&.clock.to_s
            return process_clock unless process_clock.nil? || process_clock.empty?

            'clk'
          end

          def preferred_memory_read_clock(memory_name, addr_expr)
            matching_clocks = @mod.write_ports.filter_map do |write_port|
              next unless write_port.memory.to_s == memory_name.to_s
              next unless same_memory_addr_expr?(addr_expr, write_port.addr)

              write_port.clock.to_s
            end.reject(&:empty?).uniq

            return matching_clocks.first if matching_clocks.length == 1

            default_memory_clock(memory_name)
          end

          def same_memory_addr_expr?(left, right)
            return false if left.nil? || right.nil?
            return false unless left.class == right.class

            case left
            when IR::Signal
              left.name.to_s == right.name.to_s && left.width.to_i == right.width.to_i
            when IR::Literal
              left.value.to_i == right.value.to_i && left.width.to_i == right.width.to_i
            when IR::UnaryOp
              left.op.to_s == right.op.to_s &&
                left.width.to_i == right.width.to_i &&
                same_memory_addr_expr?(left.operand, right.operand)
            when IR::BinaryOp
              left.op.to_s == right.op.to_s &&
                left.width.to_i == right.width.to_i &&
                same_memory_addr_expr?(left.left, right.left) &&
                same_memory_addr_expr?(left.right, right.right)
            when IR::Resize
              left.width.to_i == right.width.to_i && same_memory_addr_expr?(left.expr, right.expr)
            when IR::Slice
              left.width.to_i == right.width.to_i &&
                left.range == right.range &&
                same_memory_addr_expr?(left.base, right.base)
            else
              false
            end
          end

          def connection_width(conn)
            signal = conn.signal
            return signal.width if signal.respond_to?(:width)
            return conn.width if conn.respond_to?(:width) && conn.width
            return find_width(signal.to_s) if signal

            1
          end

          def connection_value(conn, width)
            signal = conn.signal
            return emit_expr(signal) if signal.respond_to?(:width)

            resolve_signal(signal.to_s, width)
          end

          def mlir_string(value)
            escaped = value.to_s.gsub('\\', '\\\\').gsub('"', '\"')
            "\"#{escaped}\""
          end

          def instance_params_suffix(parameters, module_parameters: {})
            module_parameter_widths = {}
            module_parameters.each do |k, v|
              next unless v.is_a?(Integer)

              module_parameter_widths[k.to_s] = [v.abs.bit_length + (v.negative? ? 1 : 0), 1].max
            end

            parts = parameters.filter_map do |k, v|
              case v
              when Integer
                width = module_parameter_widths[k.to_s] || [v.abs.bit_length + (v.negative? ? 1 : 0), 1].max
                # Parameters are re-imported as integers. Preserve the sign when
                # the value fits, even if the high bit of a positive value is set.
                value = v.negative? ? normalize_const(v, width) : v & mask_for_width(width)
                "#{sanitize(k)}: i#{width} = #{value}"
              when true, false
                "#{sanitize(k)}: i1 = #{v ? 1 : 0}"
              end
            end
            return '' if parts.empty?

            "<#{parts.join(', ')}>"
          end

          def module_params_suffix(parameters)
            instance_params_suffix(parameters)
          end

          def resolve_signal(name, width)
            key = name.to_s
            return @values[key] if @values.key?(key)

            if @internal_assign_targets.include?(key)
              return probe_llhd_signal(key, width)
            end

            if @instance_output_tokens.key?(key)
              @values[key] = @instance_output_tokens[key]
              return @values[key]
            end

            if input_port?(key)
              value = "%#{sanitize(key)}"
              @values[key] = value
              return value
            end

            if @resolving.include?(key)
              return emit_zero(width)
            end

            assigned_exprs = @assigns_by_target[key]
            if assigned_exprs && !assigned_exprs.empty?
              assigned = preferred_assigned_expr(key, assigned_exprs)
              # HW modules permit forward SSA references. A latch may hold
              # through a mux or its folded one-bit AND/OR equivalent.
              gate = assigned.is_a?(IR::BinaryOp) && assigned.width == 1 && %i[& |].include?(assigned.op.to_sym)
              if (assigned.is_a?(IR::Mux) || gate) && IR.references_signal?(assigned, key) &&
                 feedback_mask(assigned, key).positive?
                @values[key] = @feedback_tokens[assigned.object_id] = named_token(sanitize(key), assigned.width)
              end
              @resolving << key
              @values[key] = emit_expr(assigned)
              @resolving.delete(key)
              return @values[key]
            end

            unless @mod.ports.any? { |port| port.name.to_s == key } ||
                   @mod.nets.any? { |net| net.name.to_s == key } ||
                   @mod.regs.any? { |reg| reg.name.to_s == key }
              raise ArgumentError, "Unresolved signal #{key.inspect} in #{@mod.name}"
            end

            # Undriven declared storage starts at zero in the two-state model.
            @values[key] = emit_zero(width)
          end

          def emit_expr(expr)
            # Signals already have a per-name cache in resolve_signal. A hold
            # branch may share the exact signal node with its caller.
            return resolve_signal(expr.name.to_s, expr.width) if expr.is_a?(IR::Signal)

            expr_key = expr.object_id
            return @expr_values[expr_key] if @expr_values.key?(expr_key)

            if @active_exprs.include?(expr_key)
              return emit_zero(expr.respond_to?(:width) ? expr.width : 1)
            end

            @active_exprs << expr_key
            start = @lines.size
            case expr
            when IR::Literal
              emitted = emit_const(expr.value, expr.width)
            when IR::BinaryOp
              emitted = emit_binary(expr)
            when IR::UnaryOp
              emitted = emit_unary(expr)
            when IR::Mux
              cond_raw = emit_expr(expr.condition)
              cond_width = expr.condition.respond_to?(:width) ? expr.condition.width : find_value_width(cond_raw)
              cond = resize_value(cond_raw, cond_width, 1)

              if !@feedback_tokens.key?(expr_key) && (cond_literal = literal_value_for(cond))
                chosen_expr = cond_literal.to_i.zero? ? expr.when_false : expr.when_true
                chosen_raw = emit_expr(chosen_expr)
                chosen_width = chosen_expr.respond_to?(:width) ? chosen_expr.width : find_value_width(chosen_raw)
                emitted = resize_value(chosen_raw, chosen_width, expr.width)
                @expr_values[expr_key] = emitted
                return emitted
              end

              tval_raw = emit_expr(expr.when_true)
              twidth = expr.when_true.respond_to?(:width) ? expr.when_true.width : find_value_width(tval_raw)
              tval = resize_value(tval_raw, twidth, expr.width)

              fval_raw = emit_expr(expr.when_false)
              fwidth = expr.when_false.respond_to?(:width) ? expr.when_false.width : find_value_width(fval_raw)
              fval = resize_value(fval_raw, fwidth, expr.width)

              out = @feedback_tokens[expr_key] || fresh(expr.width)
              @lines << "  #{out} = comb.mux #{cond}, #{tval}, #{fval} : #{iwidth(expr.width)}"
              emitted = out
            when IR::Slice
              emitted = emit_slice(expr)
            when IR::Concat
              emitted = emit_concat(expr)
            when IR::Resize
              emitted = emit_resize(expr)
            when IR::Case
              emitted = emit_case(expr)
            when IR::MemoryRead
              emitted = emit_memory_read(expr)
            else
              emitted = emit_zero(expr.respond_to?(:width) ? expr.width : 1)
            end

            origin = @assign_origins[expr]
            if origin && @lines.size > start && @lines.last.lstrip.start_with?("#{emitted} =")
              locate(*origin)
            end
            @expr_values[expr_key] = emitted
            emitted
          ensure
            @active_exprs.delete(expr_key) if expr_key
          end

          # Word-level feedback can be a DAG at bit granularity. If a slice
          # reaches a concatenation already being emitted, materialize only
          # the requested bits. Reading the whole bus here would accidentally
          # replace independent data with the cycle guard's zero.
          def packed_backedge(source, low, width)
            seen = Set.new
            while source.is_a?(IR::Signal)
              key = source.name.to_s
              return unless seen.add?(key) && !@values.key?(key)

              drivers = @assigns_by_target.fetch(key, [])
              return unless drivers.one?

              source = drivers.first
            end
            return unless source.is_a?(IR::Concat) && @active_exprs.include?(source.object_id)
            return if low + width > source.width

            cursor = source.width
            parts = source.parts.filter_map do |part|
              cursor -= part.width
              first = [low - cursor, 0].max
              last = [low + width - cursor, part.width].min
              next unless first < last
              next part if first.zero? && last == part.width

              IR::Slice.new(base: part, width: last - first, range: first...last)
            end
            return unless parts.sum(&:width) == width

            parts.one? ? parts.first : IR::Concat.new(parts: parts, width: width)
          end

          def emit_slice(expr)
            range_end = expr.range.end.to_i
            range_end -= 1 if expr.range.exclude_end?
            low = [expr.range.begin.to_i, range_end].min
            target_width = [expr.width.to_i, 1].max
            source = expr.base
            if source.is_a?(IR::Signal) && !@resolving.empty? &&
               (part = packed_backedge(source, low, target_width))
              return emit_expr(part)
            end

            # A raised fixed-width operation may be expressed as the low
            # bits of a wider DSL sum or product. Emit it at operand width
            # without first extending both inputs and discarding high bits.
            if low.zero? && source.is_a?(IR::BinaryOp)
              return emit_expr(source) if source.width == target_width
              if %i[+ *].include?(source.op.to_sym) && source.width > target_width &&
                 source.left.width == target_width && source.right.width == target_width
                return emit_binary(source, result_width: target_width)
              end
            end

            base = emit_expr(source)
            base_width = [source&.width.to_i, find_value_width(base), 1].max
            return emit_zero(target_width) if low >= base_width

            extract_width = [base_width - low, target_width].min
            extracted = fresh(extract_width)
            @lines << "  #{extracted} = comb.extract #{base} from #{low} : (#{iwidth(base_width)}) -> #{iwidth(extract_width)}"
            resize_value(extracted, extract_width, target_width)
          end

          def emit_binary(expr, result_width: expr.width)
            left = emit_expr(expr.left)
            right = emit_expr(expr.right)
            left_width = expr.left.respond_to?(:width) ? expr.left.width : find_value_width(left)
            right_width = expr.right.respond_to?(:width) ? expr.right.width : find_value_width(right)
            op = expr.op.to_s

            if (out = @feedback_tokens[expr.object_id])
              # Do not fold the operator that defines the forward reference.
              return emit_comb(op == '&' ? 'and' : 'or', resize_value(left, left_width, 1),
                               resize_value(right, right_width, 1), 1, out)
            end

            case op
            when '+', :+
              emit_comb('add', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '-', :-
              emit_comb('sub', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '*', :*
              emit_comb('mul', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when 'slt', 'sle', 'sgt', 'sge'
              cmp_width = [left_width, right_width].max
              emit_icmp(op, resize_value(left, left_width, cmp_width), resize_value(right, right_width, cmp_width), cmp_width)
            when 'divs', 'mods'
              emit_comb(op, resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '/', :/
              emit_comb('divu', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '%', :%
              emit_comb('modu', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '&', :&
              return emit_const(0, result_width) if literal_zero_value?(left)
              return emit_const(0, result_width) if literal_zero_value?(right)
              return resize_value(right, right_width, result_width) if literal_all_ones_value?(left, left_width)
              return resize_value(left, left_width, result_width) if literal_all_ones_value?(right, right_width)

              emit_comb('and', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '|', :|
              return resize_value(right, right_width, result_width) if literal_zero_value?(left)
              return resize_value(left, left_width, result_width) if literal_zero_value?(right)
              return emit_const(mask_for_width(result_width), result_width) if literal_all_ones_value?(left, left_width)
              return emit_const(mask_for_width(result_width), result_width) if literal_all_ones_value?(right, right_width)

              emit_comb('or', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '^', :^
              return resize_value(right, right_width, result_width) if literal_zero_value?(left)
              return resize_value(left, left_width, result_width) if literal_zero_value?(right)

              emit_comb('xor', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '<<', :'<<'
              emit_comb('shl', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '>>', :'>>'
              emit_comb('shru', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '>>>', :'>>>'
              emit_comb('shrs', resize_value(left, left_width, result_width), resize_value(right, right_width, result_width), result_width)
            when '==', :==
              cmp_width = [left_width.to_i, right_width.to_i, 1].max
              emit_icmp('eq', resize_value(left, left_width, cmp_width), resize_value(right, right_width, cmp_width), cmp_width)
            when '!=', :'!='
              cmp_width = [left_width.to_i, right_width.to_i, 1].max
              emit_icmp('ne', resize_value(left, left_width, cmp_width), resize_value(right, right_width, cmp_width), cmp_width)
            when '<', :<
              cmp_width = [left_width.to_i, right_width.to_i, 1].max
              emit_icmp('ult', resize_value(left, left_width, cmp_width), resize_value(right, right_width, cmp_width), cmp_width)
            when '<=', :<=
              cmp_width = [left_width.to_i, right_width.to_i, 1].max
              emit_icmp('ule', resize_value(left, left_width, cmp_width), resize_value(right, right_width, cmp_width), cmp_width)
            when '>', :>
              cmp_width = [left_width.to_i, right_width.to_i, 1].max
              emit_icmp('ugt', resize_value(left, left_width, cmp_width), resize_value(right, right_width, cmp_width), cmp_width)
            when '>=', :>=
              cmp_width = [left_width.to_i, right_width.to_i, 1].max
              emit_icmp('uge', resize_value(left, left_width, cmp_width), resize_value(right, right_width, cmp_width), cmp_width)
            else
              raise ArgumentError, "Unsupported binary operator #{op.inspect} in #{@mod.name}"
            end
          end

          def emit_unary(expr)
            operand_raw = emit_expr(expr.operand)
            operand_width = expr.operand.respond_to?(:width) ? expr.operand.width : find_value_width(operand_raw)
            op = expr.op.to_s

            case op
            when '~', :'~'
              operand = resize_value(operand_raw, operand_width, expr.width)
              all_ones = emit_const((1 << expr.width) - 1, expr.width)
              emit_comb('xor', operand, all_ones, expr.width)
            when '!', :'!'
              zero = emit_const(0, operand_width)
              emit_icmp('eq', operand_raw, zero, operand_width)
            when 'reduce_xor', '^'
              out = fresh(1)
              @lines << "  #{out} = comb.parity #{operand_raw} : #{iwidth(operand_width)}"
              out
            when 'reduce_or', :reduce_or
              zero = emit_const(0, operand_width)
              emit_icmp('ne', operand_raw, zero, operand_width)
            when 'reduce_and', :reduce_and
              all_ones = emit_const((1 << operand_width) - 1, operand_width)
              emit_icmp('eq', operand_raw, all_ones, operand_width)
            when '-', :-@
              operand = resize_value(operand_raw, operand_width, expr.width)
              zero = emit_const(0, expr.width)
              emit_comb('sub', zero, operand, expr.width)
            else
              raise ArgumentError, "Unsupported unary operator #{op.inspect} in #{@mod.name}"
            end
          end

          def emit_case(expr)
            selector = emit_expr(expr.selector)
            result = if expr.default
                       default_raw = emit_expr(expr.default)
                       default_width = expr.default.respond_to?(:width) ? expr.default.width : find_value_width(default_raw)
                       resize_value(default_raw, default_width, expr.width)
                     else
                       emit_zero(expr.width)
                     end

            expr.cases.each do |keys, value_expr|
              value_raw = emit_expr(value_expr)
              value_width = value_expr.respond_to?(:width) ? value_expr.width : find_value_width(value_raw)
              value = resize_value(value_raw, value_width, expr.width)
              Array(keys).reverse_each do |key|
                key_val = emit_const(key.to_i, expr.selector.width)
                cond = emit_icmp('eq', selector, key_val, expr.selector.width)
                mux = fresh(expr.width)
                @lines << "  #{mux} = comb.mux #{cond}, #{value}, #{result} : #{iwidth(expr.width)}"
                result = mux
              end
            end

            result
          end

          def emit_concat(expr)
            parts = expr.parts.map { |p| emit_expr(p) }
            widths = parts.map { |value| find_value_width(value) }
            types = widths.map { |width| iwidth(width) }
            concat_width = [widths.sum, 1].max
            out = fresh(concat_width)
            @lines << "  #{out} = comb.concat #{parts.join(', ')} : #{types.join(', ')}"
            resize_value(out, concat_width, expr.width)
          end

          def emit_resize(expr)
            current = emit_expr(expr.expr)
            current_width = expr.expr.width
            target_width = expr.width
            resize_value(current, current_width, target_width)
          end

          def emit_const(value, width)
            width = [width.to_i, 1].max
            normalized = normalize_const(value, width)
            out = fresh(width)
            @lines << "  #{out} = hw.constant #{normalized} : #{iwidth(width)}"
            @literal_values[out.sub(/^%/, '')] = normalized
            out
          end

          def emit_zero(width)
            emit_const(0, width)
          end

          def normalize_const(value, width)
            modulus = 1 << width
            wrapped = value.to_i % modulus
            sign_bit = 1 << (width - 1)
            return wrapped if wrapped < sign_bit

            wrapped - modulus
          end

          def resolve_clock(name)
            key = name.to_s
            return @clock_values[key] if @clock_values.key?(key)

            raw = resolve_signal(key, 1)
            raw_width = find_width(key)
            raw = resize_value(raw, raw_width, 1) if raw_width != 1

            clock = fresh(1)
            @lines << "  #{clock} = seq.to_clock #{raw}"
            @clock_values[key] = clock
          end

          def emit_icmp(pred, left, right, width = nil)
            cmp_width = width || [find_value_width(left), find_value_width(right)].max
            out = fresh(1)
            @lines << "  #{out} = comb.icmp #{pred} #{left}, #{right} : #{iwidth(cmp_width)}"
            out
          end

          def emit_comb(op, left, right, width, out = fresh(width))
            @lines << "  #{out} = comb.#{op} #{left}, #{right} : #{iwidth(width)}"
            out
          end

          def resize_value(value, current_width, target_width)
            current_width = [current_width.to_i, find_value_width(value), 1].max
            target_width = [target_width.to_i, 1].max
            return value if current_width == target_width

            if target_width < current_width
              out = fresh(target_width)
              @lines << "  #{out} = comb.extract #{value} from 0 : (#{iwidth(current_width)}) -> #{iwidth(target_width)}"
              return out
            end

            pad_width = target_width - current_width
            zero = emit_const(0, pad_width)
            out = fresh(target_width)
            @lines << "  #{out} = comb.concat #{zero}, #{value} : #{iwidth(pad_width)}, #{iwidth(current_width)}"
            out
          end

          def find_value_width(value_name)
            key = value_name.to_s.sub(/^%/, '')
            return @value_widths[key] if @value_widths.key?(key)

            if (m = key.match(/_(\d+)\z/))
              @value_widths[key] = [m[1].to_i, 1].max
              return @value_widths[key]
            end

            @value_widths[key] = 1
          end

          def literal_value_for(value_name)
            return nil unless value_name

            @literal_values[value_name.to_s.sub(/^%/, '')]
          end

          def literal_zero_value?(value_name)
            literal = literal_value_for(value_name)
            !literal.nil? && literal.to_i.zero?
          end

          def literal_all_ones_value?(value_name, width)
            literal = literal_value_for(value_name)
            return false if literal.nil?

            (literal.to_i & mask_for_width(width)) == mask_for_width(width)
          end

          def mask_for_width(width)
            (1 << [width.to_i, 1].max) - 1
          end

          def find_width(signal_name)
            @signal_widths.fetch(signal_name.to_s, 1)
          end

          def input_port?(name)
            @port_directions[name.to_s] == 'in'
          end

          def output_port?(name)
            @port_directions[name.to_s] == 'out'
          end

          def ensure_llhd_signal(name, width)
            key = name.to_s
            return @llhd_signal_tokens[key] if @llhd_signal_tokens.key?(key)

            init = emit_zero(width)
            signal_token = fresh(width)
            @lines << "  #{signal_token} = llhd.sig name #{mlir_string(key)} #{init} : #{iwidth(width)}"
            @llhd_signal_tokens[key] = signal_token
            signal_token
          end

          def probe_llhd_signal(name, width)
            key = name.to_s
            return @llhd_probe_tokens[key] if @llhd_probe_tokens.key?(key)

            signal_token = ensure_llhd_signal(key, width)
            probe_token = fresh(width)
            @lines << "  #{probe_token} = llhd.prb #{signal_token} : #{iwidth(width)}"
            @llhd_probe_tokens[key] = probe_token
            @values[key] = probe_token
          end

          def ensure_llhd_time_token
            return @llhd_time_token if @llhd_time_token

            @llhd_time_token = fresh(1)
            @lines << "  #{@llhd_time_token} = llhd.constant_time <0s, 1d, 0e>"
            @llhd_time_token
          end

          def output_self_assign?(assign, target)
            return false unless output_port?(target)
            return false unless assign.expr.is_a?(IR::Signal)

            assign.expr.name.to_s == target.to_s
          end

          def preserve_non_output_assign_target?(target, exprs, referenced_in_assign_exprs)
            return true if exprs.length > 1
            return true if exprs.any? { |expr| !expr.is_a?(IR::Signal) }
            return true if referenced_in_assign_exprs.include?(target.to_s)

            false
          end

          def collect_signal_refs_from_expr(expr, out)
            case expr
            when IR::Signal
              out << expr.name.to_s
            when IR::UnaryOp
              collect_signal_refs_from_expr(expr.operand, out)
            when IR::BinaryOp
              collect_signal_refs_from_expr(expr.left, out)
              collect_signal_refs_from_expr(expr.right, out)
            when IR::Mux
              collect_signal_refs_from_expr(expr.condition, out)
              collect_signal_refs_from_expr(expr.when_true, out)
              collect_signal_refs_from_expr(expr.when_false, out)
            when IR::Concat
              Array(expr.parts).each { |part| collect_signal_refs_from_expr(part, out) }
            when IR::Slice
              collect_signal_refs_from_expr(expr.base, out)
            when IR::Resize
              collect_signal_refs_from_expr(expr.expr, out)
            when IR::Case
              collect_signal_refs_from_expr(expr.selector, out)
              expr.cases.each_value { |branch| collect_signal_refs_from_expr(branch, out) }
              collect_signal_refs_from_expr(expr.default, out)
            when IR::MemoryRead
              collect_signal_refs_from_expr(expr.addr, out)
            end
          end

          # A blocking write to a slice preserves the other bits temporarily.
          # Only feed the old word back if some bit can survive the complete
          # chain of updates. Otherwise Arcilator sees a combinational cycle.
          def feedback_mask(expr, name, memo = {}.compare_by_identity)
            return memo[expr] if memo.key?(expr)

            width_mask = (1 << expr.width) - 1
            memo[expr] = width_mask
            bits = case expr
                   when IR::Literal then 0
                   when IR::Signal then expr.name.to_s == name ? width_mask : 0
                   when IR::Mux
                     if feedback_mask(expr.condition, name, memo).zero?
                       feedback_mask(expr.when_true, name, memo) | feedback_mask(expr.when_false, name, memo)
                     else
                       width_mask
                     end
                   when IR::BinaryOp
                     left = feedback_mask(expr.left, name, memo)
                     right = feedback_mask(expr.right, name, memo)
                     binary_feedback_mask(expr, left | right, width_mask)
                   when IR::Concat
                     expr.parts.reduce(0) do |mask, part|
                       (mask << part.width) | feedback_mask(part, name, memo)
                     end
                   when IR::Slice
                     last = expr.range.end - (expr.range.exclude_end? ? 1 : 0)
                     feedback_mask(expr.base, name, memo) >> [expr.range.begin, last].min
                   when IR::Resize then feedback_mask(expr.expr, name, memo)
                   else IR.references_signal?(expr, name) ? width_mask : 0
                   end
            memo[expr] = bits & width_mask
          end

          def binary_feedback_mask(expr, bits, width_mask)
            return 0 if bits.zero?
            return width_mask unless %i[& | ^].include?(expr.op.to_sym)

            constant = [expr.left, expr.right].find { |operand| operand.is_a?(IR::Literal) }
            return bits unless constant

            value = constant.value & ((1 << constant.width) - 1)
            case expr.op.to_sym
            when :& then bits & value
            when :| then bits & ~value
            else bits
            end
          end

          def preferred_assigned_expr(target_name, exprs)
            candidates = Array(exprs).compact
            return IR::Literal.new(value: 0, width: 1) if candidates.empty?

            non_self = candidates.reject { |expr| IR.references_signal?(expr, target_name) }
            candidates = non_self unless non_self.empty?

            non_default = candidates.reject { |expr| zero_literal?(expr) }
            candidates = non_default unless non_default.empty?

            non_literals = candidates.reject { |expr| expr.is_a?(IR::Literal) }
            if non_literals.length == 1 && non_literals.length != candidates.length
              preferred_width =
                if non_literals.first.respond_to?(:width) && non_literals.first.width
                  non_literals.first.width
                else
                  find_width(target_name)
                end
              return non_literals.first if preferred_width.to_i > 1
            end

            if candidates.length > 1
              width = find_width(target_name)
              return combine_assigned_exprs(candidates, width)
            end

            candidates.max_by { |expr| [assign_expr_priority(expr), expr.object_id] }
          end

          def combine_assigned_exprs(exprs, width)
            Array(exprs).compact.reduce do |lhs, rhs|
              IR::BinaryOp.new(
                op: :'|',
                left: lhs,
                right: rhs,
                width: width
              )
            end
          end

          def assign_expr_priority(expr)
            case expr
            when IR::Literal
              zero_literal?(expr) ? 0 : 1
            when IR::Signal
              2
            else
              3
            end
          end

          def zero_literal?(expr)
            expr.is_a?(IR::Literal) && expr.value.to_i.zero?
          end

          # Register names survive firtool and arcilator lowering. Give the
          # state its own SSA identity even when it drives an eponymous port.
          def register_token(target, width)
            # A hand-built register has no source location to restore its
            # probe name from. seed_known_widths already reserved its name.
            key = target.to_s
            if @register_names.include?(key) && !@port_directions.key?(key) &&
               !@state_origins.key?(key) && sanitize(key) == key
              return "%#{key}"
            end

            named_token("#{sanitize(target)}_q", width)
          end

          def named_token(base, width)
            name = base
            suffix = 1
            while @value_widths.key?(name) || @memory_by_name.key?(name)
              suffix += 1
              name = "#{base}_#{suffix}"
            end
            @value_widths[name] = width
            "%#{name}"
          end

          def fresh(width)
            begin
              @temp_idx += 1
              name = "rt_tmp_#{@temp_idx}_#{width}"
            end while @value_widths.key?(name) || @memory_by_name.key?(name)
            @value_widths[name] = [width.to_i, 1].max
            "%#{name}"
          end

          def fresh_token(prefix = 'tmp')
            begin
              @temp_idx += 1
              name = "rt_#{prefix}_#{@temp_idx}"
            end while @value_widths.key?(name) || @memory_by_name.key?(name)
            "%#{name}"
          end

          def iwidth(width)
            "i#{[width.to_i, 1].max}"
          end

          def sanitize(name)
            raw = name.to_s
            @sanitized_cache[raw] ||= raw.gsub(/[^A-Za-z0-9_]/, '_')
          end
        end
      end
    end
  end
end
