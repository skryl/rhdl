# frozen_string_literal: true

require_relative 'emitter'

module RHDL
  module CLI
    module Tasks
      module GameBoySchedule
        # Factor the hardware decoder into a compact switch over equivalent
        # control paths. A register used as data must remain a live operand,
        # even when some of the tests on its bits have a constant result.
        class Dispatch
          def initialize(logic, selector)
            @logic = logic
            @selector = selector
            raise 'Expected 8-bit decoder input' unless selector.width == 8
          end

          def groups(outputs)
            @pure = {}
            outputs.each_value { |node| visit(node) }
            controls = @pure.filter_map { |node, pure| [node, node] if pure && node.width == 1 }.to_h
            groups = Hash.new { |h, path| h[path] = [] }
            256.times do |input|
              known = @logic.bind(controls, @selector => input)
              path = @logic.bind(outputs, known)
              path.reject! { |name, v| v.op == :signal && v.value == name }
              groups[path] << input
            end
            groups
          end

          private

          def visit(node)
            return @pure.fetch(node) if @pure.key?(node)

            @pure[node] = if node.args.empty?
                            node == @selector || !node.constant.nil?
                          else
                            # Visit both arms even if the first is impure.
                            node.args.map { |arg| visit(arg) }.all?
                          end
          end
        end

        # A guarded schedule for one physical DMG dot. The complete transition
        # graph remains available for I/O writes, DMA, interrupts, sprite
        # fetches and any other cycle outside the frequent idle bus case.
        class Scheduler
          ROOT = 'game_boy_gameboy.gb_core.'
          MODEL = 'Vgameboy___024root'
          OUTPUTS = %w[ext_bus_addr ext_bus_a15 cart_rd cart_wr boot_rom_addr
                       lcd_ce lcd_clkena lcd_vsync lcd_data_gb].freeze

          def initialize(design)
            @design = design
            @logic = design.logic
            @updates = design.updates
            @reset = design.resets.transform_keys { |key| design.signal(key) }
            @bus = OUTPUTS.to_h { |name| [name, design.signal(name)] }
            @cart_data = design.signal('cart_di')
            @dma = signal('video_unit.dma_active_q')
            @write_n = signal('cpu.wr_n_q')
            @ir = signal('cpu.ir_q')
            @dispatch = Dispatch.new(@logic, @ir)
            @read_data = design.enabled_source(ROOT + 'cpu.di_hold_q', 8)
            raise 'Expected a CPU input mux' unless @read_data.op == :cond
            @address = cpu_address
            @draw = signal('video_unit.vram_rd')
            @scan = scan_enable('search_idx_q')
            @found = signal('video_unit.sprites_unit.sprites_found_q')
            @match = scan_enable('sprites_found_q')
            @fetch = fetch_enable
            check_inactive(@match, @scan)
            check_inactive(@fetch, @draw)
            check_inactive(@fetch, @found)
            @assumptions = idle_conditions
          end

          def generate
            [full_transition, read_mux, fast_transition, synchronize].flatten.join("\n") + "\n"
          end

          private

          # Reconcile Verilator's shadow registers and event history after a
          # scheduled batch. The ordinary settle pass then computes all debug
          # and data outputs without clocking the final rising edge a second time.
          def synchronize
            mirrors = @design.fields.keys.grep(/\A__Vdly/).map do |field|
              source = field.delete_prefix('__Vdly__')
              raise "Unsupported Verilator update temporary #{field}" if source == field

              "r.#{field} = r.#{@design.field(source)};"
            end
            ["void #{MODEL}___eval_settle(#{MODEL}*);",
             "void #{MODEL}___eval_triggers__act(#{MODEL}*);",
             "inline void synchronize_verilator(#{MODEL}& r) {", mirrors,
             "#{MODEL}___eval_settle(&r);", "#{MODEL}___eval_triggers__act(&r);", '}']
          end

          def signal(name)
            @design.signal(ROOT + name)
          end

          def update(name)
            @updates.fetch(ROOT + name)
          end

          def bind(node, values)
            @logic.bind({ result: node }, values).fetch(:result)
          end

          def check_inactive(node, gate)
            return if node.width == 1 && bind(node, gate => 0).constant == 0

            raise 'Unsupported Verilator enable gate'
          end

          def fetch_enable
            elapsed = update('video_unit.obj_elapsed_q')
            idle = elapsed.args.first
            unless elapsed.op == :cond && idle.op == :or && idle.args.first.op == :not
              raise 'Unexpected sprite fetch enable'
            end

            idle.args.first.args.first
          end

          def scan_enable(counter)
            value = update("video_unit.sprites_unit.#{counter}")
            raise 'Unexpected OAM counter' unless value.op == :cond && value.args.last.op == :cond

            value.args.last.args.first
          end

          # A non-DMA cycle reuses the already settled bus address. Confirm
          # both halves are contiguous slices of the same hardware value.
          def cpu_address
            lo = bind(@bus.fetch('ext_bus_addr'), @dma => 0)
            hi = bind(@bus.fetch('ext_bus_a15'), @dma => 0)
            unless lo.op == :sel && hi.op == :sel && lo.args.first == hi.args.first &&
                   lo.args[1].constant == 0 && hi.args[1].constant == 15 && lo.width == 15 && hi.width == 1
              raise 'Unexpected Game Boy cartridge address selection'
            end
            lo.args.first
          end

          def idle_conditions
            conditions = { signal('audio_unit.powered_q') => 1 }
            %w[cpu.int_cycle_q cpu.locked_q stopped_q video_unit.dma_active_q
               video_unit.obj_elapsed_q link_unit.transfer_active_q audio_unit.frame_tick_q
               audio_unit.frame_pending_q].each { |key| conditions[signal(key)] = 0 }
            (1..4).each do |channel|
              %w[start extra delay].each { |name| conditions[signal("audio_unit.#{name}#{channel}_q")] = 0 }
              conditions[signal("audio_unit.channel#{channel}.apply_envelope_q")] = 0 unless channel == 3
            end
            8.times { |i| conditions[signal("video_unit.fifo_obj_#{i}_q")] = 0 }
            @reset.each_key { |node| conditions[node] = 0 }
            conditions
          end

          def changed(outputs, known)
            @logic.bind(outputs, known).reject do |name, value|
              old = @design.signal(name)
              value == old || (known.key?(old) && value.constant == known.fetch(old))
            end
          end

          def full_transition
            pre = Emitter.new(@design)
            previous = @reset.keys.to_h { |node| [node, pre.emit(node)] }
            writes = pre.memory_writes + pre.capture(@updates)
            post = Emitter.new(@design, 'post')
            outputs = post.capture(@bus.merge('cart_di' => @cart_data))
            ["__attribute__((noinline)) void fallback_dot(#{MODEL}& r) {",
             pre.lines, writes, asynchronous_resets(previous), post.lines, outputs, '}']
          end

          def asynchronous_resets(previous = {})
            @reset.map do |node, values|
              post = Emitter.new(@design, 'async')
              condition = post.emit(node)
              condition = "!#{previous.fetch(node)} && #{condition}" if previous.key?(node)
              writes = post.capture(values)
              [post.lines, "if (#{condition}) {", writes, '}']
            end
          end

          # Leave the priority chain intact so ordinary cartridge fetches do
          # not eagerly evaluate every possible I/O source.
          def read_mux
            code = Emitter.new(@design, 'read')
            node = bind(@read_data, @address => @logic.local('cpu_addr', 16))
            while node.op == :cond
              test, source, node = node.args
              guard = code.emit(test)
              branch = code.branch('src')
              result = branch.emit(source)
              code.lines.push("if (#{guard}) {", *branch.lines, "return #{result};", '}')
            end
            result = code.emit(node)
            ["inline uint32_t read_cpu(#{MODEL}& r, uint32_t cpu_addr) {", code.lines, "return #{result};", '}']
          end

          def switch(outputs, parent)
            index = Array.new(256)
            cases = @dispatch.groups(outputs).each_with_index.map do |(values, codes), i|
              codes.each { |code| index[code] = i }
              body = parent.branch('decode')
              assignments = yield body, values
              ["case #{i}: {", body.lines, assignments, 'break; }']
            end
            ["static constexpr uint8_t decode[] = {#{index.join(', ')}};",
             "switch (decode[#{parent.emit(@ir)}]) {", cases, 'default: __builtin_unreachable(); }']
          end

          def cpu_transition(pre, cpu, known)
            phase = signal('cpu.t_state_q')
            prefix = signal('cpu.cb_prefix_q')
            # For a CB instruction the hardware decodes a separate extended
            # opcode. Emit that logic directly and group only the base opcodes.
            paths = [1, 0].map do |cb|
              cases = (1..4).map do |t|
                active = changed(cpu, known.merge(phase => t, prefix => cb))
                if cb == 1
                  extended = pre.branch('cb')
                  writes = extended.capture(active)
                  body = [extended.lines, writes]
                else
                  body = switch(active, pre) { |emitter, assignments| emitter.capture(assignments) }
                end
                ["case #{t}: {", body, 'break; }']
              end
              ["switch (#{pre.emit(phase)}) {", cases, 'default: fallback_dot(r); return false; }']
            end
            ["if (#{pre.emit(prefix)}) {", paths.first, '} else {', paths.last, '}']
          end

          # A register proven unchanged by both the normal transition
          # and all asynchronous reset actions can only change on entry
          # or after a complete fallback edge. Recheck all other signals.
          def guard(pre, idle)
            reset = @reset.values.flat_map(&:keys)
            stable, active = @assumptions.partition do |node, bit|
              update = idle.fetch(node.value, node)
              node.op == :signal && idle.key?(node.value) && !reset.include?(node.value) &&
                (update == node || update.constant == bit)
            end

            tests = lambda do |items|
              next '0U' if items.empty?

              items.map { |node, bit| "(#{pre.emit(node)} ^ #{bit}U)" }.join(' | ')
            end
            check = "(#{tests.call(active)}) || (!held && (#{tests.call(stable)}))"
            pre.lines << "if (#{check}) { fallback_dot(r); return false; }"
            { @match => pre.emit(@scan), @fetch => "#{pre.emit(@draw)} && #{pre.emit(@found)}" }.each do |node, enable|
              check = pre.branch('check')
              active = check.emit(node)
              pre.lines.push("if (#{enable}) {", *check.lines, "if (#{active}) { fallback_dot(r); return false; }", '}')
            end
          end

          def cone(outputs)
            found = {}
            visit = lambda do |node|
              next if found.key?(node)

              found[node] = true
              node.args.each(&visit)
            end
            outputs.each(&visit)
            found.keys
          end

          def audio_ticks
            phase = signal('audio_unit.phase_q')
            %w[channel3.sample_valid_q channel4.noise_bit_q].map do |key|
              tick = cone([update("audio_unit.#{key}")]).find { |v| v.op == :and && v.args.include?(phase) }
              raise "Missing audio clock enable for #{key}" unless tick

              tick
            end
          end

          # These blocks can commit after the CPU because their active paths
          # only read old values from their own unit and the VRAM read ports.
          # Outside the respective enable periods, specialize away idle cones.
          def peripheral(pre, updates, known, enables, committed)
            active = changed(updates, known)
            cone(active.values).each do |node|
              if node.op == :local || (node.op == :signal && committed.key?(node.value))
                raise "Unexpected dependency on a committed value #{node.value}"
              end
            end
            gate = enables.map { |node| pre.emit(node) }.join(' | ')
            on = pre.branch('active')
            off = pre.branch('idle')
            writes = on.capture(active)
            idle = off.capture(changed(active, enables.to_h { |node| [node, 0] }))
            ["if (#{gate}) {", on.lines, writes, '} else {', off.lines, idle, '}']
          end

          # Find the write enables in the register logic. Advance through
          # shared AND terms (e.g. a bus request) to the individual selects.
          # Prove that deasserting those selects yields exactly the no-write
          # graph. A change to the hardware cannot silently hide a side effect.
          def register_write_gates(known, idle)
            live = @logic.bind(@updates, known)
            users = Hash.new { |h, key| h[key] = [] }
            cone(live.values).each { |node| node.args.each { |arg| users[arg] << node } }
            active = @logic.apply(:not, 1, @write_n)
            gates = users.fetch(active).flat_map do |gate|
              uses = users[gate]
              if !live.value?(gate) && !uses.empty? && uses.all? { |node| node.op == :and && node.width == 1 }
                uses
              else
                gate
              end
            end.uniq
            disabled = gates.to_h { |gate| [gate, 0] }
            unless gates.all? { |gate| gate.width == 1 } && @logic.bind(live, disabled) == idle
              raise 'Unsupported DMG register write path'
            end

            gates
          end

          # Capture the old address and data before any clocked store. A
          # register side effect or multiple simultaneous memory writes
          # require the complete transition. Commit a lone byte only after
          # all CPU and device reads, preserving read-before-write behavior.
          def pending_write(pre, known, idle)
            stage = pre.branch('store')
            gates = register_write_gates(known, idle)
            tests = gates.map { |node| stage.emit(bind(node, @write_n => 0)) }
            stage.lines << "if (#{tests.join(' | ')}) { fallback_dot(r); return false; }"
            writes = stage.memory_writes(known.merge(@write_n => 0)) do |test, target, data|
              ["if (#{test}) {", 'if (target) { fallback_dot(r); return false; }',
               "target = &(#{target});", "value = #{data};", '}']
            end
            ['uint8_t* target = nullptr;', 'uint32_t value = 0;',
             "if (!#{pre.emit(@write_n)}) {", stage.lines, writes, '}']
          end

          def fast_transition
            pre = Emitter.new(@design)
            known = @assumptions.merge(@match => 0, @fetch => 0, @address => @logic.local('cpu_addr', 16),
                                       @read_data => @logic.local('read_cpu(r, cpu_addr)', 8))
            dry = known.merge(@write_n => 1)
            @design.writes.each_value do |write|
              raise 'Unguarded DMG memory write' unless bind(write.enable, dry).constant == 0
            end
            idle = @logic.bind(@updates, dry)
            guard(pre, idle)
            pre.lines << 'const uint32_t cpu_addr = r.ext_bus_addr | (uint32_t(r.ext_bus_a15) << 15);'
            pre.lines << pending_write(pre, known, idle)
            state = idle.group_by { |name, _| name.delete_prefix(ROOT).split('.').first }
            cpu = state.delete('cpu').to_h
            sound = state.delete('audio_unit').to_h
            audio = peripheral(pre, sound, known, audio_ticks, cpu)
            video = peripheral(pre, state.delete('video_unit').to_h, known, [@draw], cpu.merge(sound))
            rest = changed(state.values.flatten(1).to_h, known)
            raise 'DMG bus can change owners' if rest.key?(@dma.value)

            stores = pre.capture(rest)
            ["inline bool fast_dot(#{MODEL}& r, bool held) {", pre.lines, cpu_transition(pre, cpu, known),
             audio, video, stores, 'if (target) *target = value;', asynchronous_resets, bus_outputs, 'return true;', '}']
          end

          def bus_outputs
            post = Emitter.new(@design, 'bus')
            mc = signal('cpu.m_cycle_q')
            first = post.emit(bind(@address, mc => 1))
            other = switch({ address: @address }, post) do |arm, values|
              "next_addr = #{arm.emit(values.fetch(:address))};"
            end
            post.lines.push('uint32_t next_addr;', "if (#{post.emit(mc)} == 1U) { next_addr = #{first}; } else {",
                            other, '}')
            bindings = { @address => @logic.local('next_addr', 16), @dma => 0 }
            pins = post.capture(@logic.bind(@bus, bindings))
            write = post.branch('wr')
            data = write.emit(bind(@cart_data, bindings))
            [post.lines, pins, 'if (r.cart_wr) {', write.lines, "r.cart_di = #{data};", '}']
          end
        end
      end
    end
  end
end
