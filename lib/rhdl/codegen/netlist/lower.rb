# frozen_string_literal: true

require 'fileutils'
require_relative 'ir'
require_relative 'primitives'
require_relative 'toposort'
require_relative '../circt/design'
require_relative 'bit_vectors'

module RHDL
  module Codegen
    module Netlist
      # Bit-blast the verified, flattened CIRCT operations. Instance classes
      # are only needed to elaborate the actual parameter and memory bindings.
      class Lower
        include BitVectors
        Ops = CIRCT::IR

        def self.from_components(components, name: 'design')
          new(components, name: name).lower
        end

        def initialize(components, name:)
          if components.is_a?(CIRCT::Design)
            @design = components
          else
            @components = components
          end
          @name = name
          @ir = IR.new(name: name)
          @net_map = {}
        end

        def lower
          @primitives = {}
          if @design
            lower_design(@design, standalone_ports(@design))
          else
            build_net_map
            @components.each do |component|
              lower_design(CIRCT::Design.from_instance(component), wired_signals(component))
            end
          end
          @ir.set_schedule(Toposort.schedule(@ir.gates))
          dump_netlist if ENV.fetch('RHDL_DUMP_NETLIST', '0') == '1'
          @ir
        end

        private

        def dump_netlist
          FileUtils.mkdir_p('tmp/netlists')
          File.write("tmp/netlists/#{@name}.json", @ir.to_json)
        end

        def wires
          @components.flat_map do |component|
            component.inputs.values + component.outputs.values + component.internal_signals.values
          end
        end

        def build_net_map
          wire_bits = {}
          index = 0

          wires.each do |wire|
            wire.width.times do |bit|
              wire_bits[[wire, bit]] = index
              index += 1
            end
          end

          parent = Array.new(index) { |i| i }

          find = lambda do |i|
            while parent[i] != i
              parent[i] = parent[parent[i]]
              i = parent[i]
            end
            i
          end

          union = lambda do |a, b|
            ra = find.call(a)
            rb = find.call(b)
            parent[rb] = ra unless ra == rb
          end

          wires.each do |wire|
            next unless wire.driver

            wire.width.times do |bit|
              source = wire_bits[[wire.driver, bit]]
              dest = wire_bits[[wire, bit]]
              next unless source && dest

              union.call(dest, source)
            end
          end

          root_to_net = {}
          wire_bits.each do |(wire, bit), node|
            root = find.call(node)
            root_to_net[root] ||= @ir.new_net
            @net_map[[wire, bit]] = root_to_net[root]
          end

          @components.each do |component|
            component.inputs.each do |name, wire|
              @ir.add_input("#{component.name}.#{name}", map_bus(wire))
            end
            component.outputs.each do |name, wire|
              @ir.add_output("#{component.name}.#{name}", map_bus(wire))
            end
          end
        end

        def map_bus(wire)
          (0...wire.width).map { |bit| @net_map[[wire, bit]] }
        end

        def wired_signals(component)
          signals = {}
          [component.inputs, component.outputs, component.internal_signals].each do |wires|
            wires.each { |name, wire| signals[name.to_s] = map_bus(wire) }
          end
          signals
        end

        # A standalone design has no Ruby wires. Expose its bound top ports
        # and allocate each bus directly from the CIRCT types.
        def standalone_ports(design)
          design.top.ports.to_h do |port|
            name = "#{design.top.name}.#{port.name}"
            bits = Array.new(port.width) { @ir.new_net }
            case port.direction.to_s
            when 'in' then @ir.add_input(name, bits)
            when 'out' then @ir.add_output(name, bits)
            else raise ArgumentError, "Unsupported CIRCT port direction for #{name}"
            end
            [port.name.to_s, bits]
          end
        end

        def lower_design(design, signals)
          if design.external_state_modules.any?
            names = design.external_state_modules.join(', ')
            raise ArgumentError, "Unsupported component with state updated outside CIRCT: #{names}"
          end

          mod = design.flat
          @signals = signals
          @expressions = {}.compare_by_identity
          @divisions = {}
          (mod.nets + mod.regs).each do |wire|
            @signals[wire.name.to_s] ||= Array.new(wire.width) { @ir.new_net }
          end
          mod.assigns.each do |assign|
            @signals[assign.target.to_s] ||= Array.new(assign.expr.width) { @ir.new_net }
          end
          allocate_memories(mod)
          @latch_complements = {}
          mod.assigns.each do |assign|
            expr = assign.expr
            next unless expr.is_a?(Ops::UnaryOp) && expr.op.to_sym == :~ && expr.operand.is_a?(Ops::Signal)

            @latch_complements[expr.operand.name.to_s] = assign
          end
          latched = {}
          mod.assigns.each do |assign|
            next unless infer_latch(assign.target.to_s, assign.expr, signal(assign.target))

            latched[assign] = true
            latched[@latch_complements[assign.target.to_s]] = true
          end
          mod.assigns.each do |assign|
            next if latched[assign]

            targets = signal(assign.target)

            connect(targets, expression(assign.expr, outputs: targets))
          end
          presets = mod.regs.to_h { |reg| [reg.name.to_s, reg.initial_value] }
          mod.processes.each { |process| lower_process(process, presets) }
          lower_memory_ports(mod)
        end

        def signal(name)
          @signals.fetch(name.to_s) { raise ArgumentError, "Unresolved CIRCT net #{name.inspect}" }
        end

        def connect(targets, sources)
          sources = resize(sources, targets.size)
          targets.each_with_index do |target, i|
            @ir.add_gate(type: :buf, inputs: [sources[i]], output: target) unless target == sources[i]
          end
        end

        # An enable mux feeding a reset-priority set/hold mux describes an
        # SR latch. Lower feedback as storage, never a combinational loop.
        def infer_latch(name, expr, targets)
          return false unless targets.one? && expr.is_a?(Ops::Mux)

          hold = ->(node) { node.is_a?(Ops::Signal) && node.name.to_s == name }
          reset = expr.when_true
          return false unless hold.call(expr.when_false) && reset.is_a?(Ops::Mux)
          return false unless reset.when_true.is_a?(Ops::Literal) && reset.when_true.value.zero?

          set = reset.when_false
          return false unless set.is_a?(Ops::Mux) && hold.call(set.when_false)
          return false unless set.when_true.is_a?(Ops::Literal) && set.when_true.value == 1

          complement = @latch_complements[name]
          qn = complement ? signal(complement.target).first : @ir.new_net
          @ir.add_sr_latch(s: expression(set.condition).first, r: expression(reset.condition).first,
                           en: expression(expr.condition).first, q: targets.first, qn: qn)
          true
        end

        def lower_process(process, presets)
          state = next_state(process.statements)
          unless process.clocked
            state.each { |name, bits| connect(signal(name), bits) }
            return
          end

          clock = signal(process.clock).first if process.clock
          reset = signal(process.reset).first if process.reset
          reset = gate(:not, reset) if reset && process.reset_active_low
          state.each do |name, bits|
            reset_value = process.reset_values[name.to_sym] || process.reset_values[name]
            preset = presets[name.to_s]
            signal(name).each_with_index do |out, i|
              @ir.add_dff(d: bits[i], q: out, clock: clock, rst: reset_value.nil? ? nil : reset,
                          async_reset: process.reset_kind == :async && !reset.nil? && !reset_value.nil?,
                          reset_value: reset_value.to_i[i], initial_value: preset&.[](i))
            end
          end
        end

        # Evaluate nonblocking assignments against the old state. A missing
        # branch keeps the previous assignment or, by default, the register.
        def next_state(statements, previous = {})
          result = previous.dup
          statements.each do |stmt|
            case stmt
            when Ops::SeqAssign
              name = stmt.target.to_s
              result[name] = resize(expression(stmt.expr), signal(name).size)
            when Ops::If
              select = expression(stmt.condition).first
              yes = next_state(stmt.then_statements, result)
              no = next_state(stmt.else_statements, result)
              (yes.keys | no.keys).each do |name|
                result[name] = select_bits(select, yes.fetch(name) { signal(name) }, no.fetch(name) { signal(name) })
              end
            else
              raise ArgumentError, "Unsupported CIRCT statement #{stmt.class}"
            end
          end
          result
        end

        def allocate_memories(mod)
          # Unconnected child inputs are explicit constant assignments after
          # flattening. A tied-low write port leaves only the initial image.
          literals = mod.assigns.each_with_object({}) do |assign, map|
            map[assign.target.to_s] = assign.expr if assign.expr.is_a?(Ops::Literal)
          end
          @writes = mod.write_ports.reject do |port|
            enable = port.enable
            enable = literals[enable.name.to_s] if enable.is_a?(Ops::Signal)
            enable.is_a?(Ops::Literal) && enable.value.zero?
          end.group_by { |port| port.memory.to_s }

          @memories = {}
          mod.memories.each do |memory|
            name = memory.name.to_s
            data = memory.initial_data || []
            @memories[name] = if @writes.key?(name)
                                Array.new(memory.depth) { Array.new(memory.width) { @ir.new_net } }
                              elsif data.all? { |word| word.to_i.zero? }
                                # Out-of-range reads also return zero.
                                [literal(0, memory.width)]
                              else
                                Array.new(memory.depth) { |i| literal(data[i].to_i, memory.width) }
                              end
          end
        end

        def lower_memory_ports(mod)
          mod.memories.each do |memory|
            ports = @writes[memory.name.to_s]
            next unless ports

            controls = ports.map do |port|
              [signal(port.clock).first, expression(port.enable).first,
               expression(port.addr), resize(expression(port.data), memory.width)]
            end
            @memories.fetch(memory.name.to_s).each_with_index do |outputs, address|
              # A word is one state element. Multiple write ports compete
              # only on a rising edge of their respective clocks.
              writes = controls.map do |clock, enable, addr, bits|
                [clock, gate(:and, enable, match_integer(addr, address)), bits]
              end
              clock, enable, data = writes.first
              value = memory.initial_data&.[](address).to_i
              outputs.each_with_index do |net, i|
                others = writes.drop(1).map { |clk, en, bits| { clock: clk, en: en, d: bits[i] } } if writes.size > 1
                @ir.add_dff(d: data[i], q: net, clock: clock, en: enable, reset_value: value[i], other_writes: others)
              end
            end
          end
          mod.sync_read_ports.each do |port|
            outputs = signal(port.data)
            inputs = resize(read_memory(port.memory, expression(port.addr)), outputs.size)
            enable = expression(port.enable).first if port.enable
            clock = signal(port.clock).first
            outputs.each_with_index { |out, i| @ir.add_dff(d: inputs[i], q: out, clock: clock, en: enable) }
          end
        end

        def read_memory(name, address)
          choices = @memories.fetch(name.to_s)
          empty = Array.new(choices.first.size, zero)
          address.each do |bit|
            choices = choices.each_slice(2).map { |a, b| select_bits(bit, b || empty, a) }
          end
          choices.fetch(0)
        end

        def expression(expr, outputs: nil)
          @expressions[expr] ||= begin
            width = expr.width
            bits = case expr
                   when Ops::Signal then signal(expr.name)
                   when Ops::Literal then literal(expr.value, width)
                   when Ops::UnaryOp then unary(expr, outputs)
                   when Ops::BinaryOp then binary(expr, outputs)
                   when Ops::Mux
                     select_bits(expression(expr.condition).first,
                                 resize(expression(expr.when_true), width),
                                 resize(expression(expr.when_false), width), outputs)
                   when Ops::Slice
                     last = expr.range.end - (expr.range.exclude_end? ? 1 : 0)
                     expression(expr.base).slice([expr.range.begin, last].min, width) || []
                   when Ops::Concat then expr.parts.reverse.flat_map { |part| expression(part) }
                   when Ops::Resize then expression(expr.expr)
                   when Ops::Case then case_expression(expr)
                   when Ops::MemoryRead then read_memory(expr.memory, expression(expr.addr))
                   else
                     raise ArgumentError, "Unsupported CIRCT expression #{expr.class}"
                   end
            resize(bits, width)
          end
        end

        def case_expression(expr)
          selector = expression(expr.selector)
          result = expr.default ? resize(expression(expr.default), expr.width) : literal(0, expr.width)
          expr.cases.to_a.reverse_each do |values, body|
            matches = Array(values).map { |key| match_integer(selector, key.to_i) }
            result = select_bits(reduce(:or, matches), resize(expression(body), expr.width), result)
          end
          result
        end

        def unary(expr, outputs)
          operand = expression(expr.operand)
          case expr.op.to_sym
          when :~, :not
            resize(operand, expr.width).each_with_index.map { |bit, i| gate(:not, bit, output: outputs&.[](i)) }
          when :&, :reduce_and then [reduce(:and, operand)]
          when :|, :reduce_or then [reduce(:or, operand)]
          when :^, :reduce_xor then [reduce(:xor, operand)]
          when :! then [gate(:not, reduce(:or, operand))]
          when :- then subtract(literal(0, expr.width), resize(operand, expr.width)).first
          else raise ArgumentError, "Unsupported CIRCT unary op #{expr.op}"
          end
        end

        def binary(expr, outputs)
          return expression(expr.lower_signed, outputs: outputs) if expr.signed?

          op = expr.op.to_sym
          left = expression(expr.left)
          right = expression(expr.right)
          width = expr.width
          if %i[== != < > <= >=].include?(op)
            common = [left.size, right.size].max
            return [compare(op, resize(left, common), resize(right, common))]
          end

          a = resize(left, width)
          b = resize(right, width)
          case op
          when :&, :|, :^
            primitive = { :& => :and, :| => :or, :^ => :xor }.fetch(op)
            a.each_index.map { |i| gate(primitive, a[i], b[i], output: outputs&.[](i)) }
          when :+ then add(a, b)
          when :- then subtract(a, b).first
          when :* then multiply(a, b)
          when :/, :%
            quotient, remainder = @divisions[[a, b]] ||= divide(a, b)
            op == :/ ? quotient : remainder
          when :<<, :>> then shift(a, right, op)
          else raise ArgumentError, "Unsupported CIRCT binary op #{expr.op}"
          end
        end
      end
    end
  end
end
