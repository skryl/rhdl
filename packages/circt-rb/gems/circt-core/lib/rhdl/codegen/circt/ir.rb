# frozen_string_literal: true

require_relative '../../support/signed'

module RHDL
  module Codegen
    module CIRCT
      module IR
        # Above this depth, keep indexed RAM operations instead of expanding
        # a register and its write logic for every element.
        MAX_REGISTER_ARRAY_DEPTH = 512

        class Package
          attr_reader :modules

          def initialize(modules:)
            @modules = modules
          end
        end

        class ModuleOp
          attr_reader :name, :ports, :nets, :regs, :assigns, :processes, :instances,
                      :memories, :write_ports, :sync_read_ports, :parameters

          def initialize(name:, ports:, nets:, regs:, assigns:, processes:, instances: [],
                         memories: [], write_ports: [], sync_read_ports: [], parameters: {})
            @name = name
            @ports = ports
            @nets = nets
            @regs = regs
            @assigns = assigns
            @processes = processes
            @instances = instances
            @memories = memories
            @write_ports = write_ports
            @sync_read_ports = sync_read_ports
            @parameters = parameters
          end

          def with(name: @name, instances: @instances, parameters: @parameters)
            self.class.new(name: name, ports: ports, nets: nets, regs: regs, assigns: assigns,
                           processes: processes, instances: instances, memories: memories,
                           write_ports: write_ports, sync_read_ports: sync_read_ports, parameters: parameters)
          end
        end

        class Port
          attr_reader :name, :direction, :width, :default

          def initialize(name:, direction:, width:, default: nil)
            @name = name
            @direction = direction
            @width = width
            @default = default
          end
        end

        class Net
          attr_reader :name, :width

          def initialize(name:, width:)
            @name = name
            @width = width
          end
        end

        class Reg
          attr_reader :name, :width, :reset_value, :initial_value

          def initialize(name:, width:, reset_value: nil, initial_value: nil)
            @name = name
            @width = width
            @reset_value = reset_value
            @initial_value = initial_value
          end

          # Runtime JSON's reset_value initializes storage on creation and
          # simulator reset. A hardware reset is part of the process itself.
          def startup_value
            initial_value || reset_value
          end
        end

        class Assign
          attr_reader :target, :expr, :origin

          def initialize(target:, expr:, origin: nil)
            @origin = origin
            @target = target
            @expr = expr
          end
        end

        class Process
          attr_reader :name, :clock, :sensitivity_list, :statements, :clocked,
                      :reset, :reset_kind, :reset_active_low, :reset_values

          def initialize(name:, statements:, clocked:, clock: nil, sensitivity_list: [],
                         reset: nil, reset_kind: :async, reset_active_low: false, reset_values: {})
            @name = name
            @statements = statements
            @clocked = clocked
            @clock = clock
            @sensitivity_list = sensitivity_list
            @reset = reset
            @reset_kind = reset_kind
            @reset_active_low = !!reset_active_low
            @reset_values = (reset_values || {}).each_with_object({}) { |(key, value), acc| acc[key.to_s] = value }
          end

          # Transforming a statement must preserve the entire event control.
          def with_statements(statements, reset_values: @reset_values)
            self.class.new(name: name, statements: statements, clocked: clocked, clock: clock,
                           sensitivity_list: sensitivity_list, reset: reset, reset_kind: reset_kind,
                           reset_active_low: reset_active_low, reset_values: reset_values)
          end
        end

        class SeqAssign
          attr_reader :target, :expr, :origin

          def initialize(target:, expr:, origin: nil)
            @origin = origin
            @target = target
            @expr = expr
          end
        end

        class If
          attr_reader :condition, :then_statements, :else_statements

          def initialize(condition:, then_statements:, else_statements: [])
            @condition = condition
            @then_statements = then_statements
            @else_statements = else_statements
          end
        end

        # Expressions form shared graphs. Visit a node only once, even when
        # scanning a long chain of conditional updates to the same word.
        def self.references_signal?(expr, target, seen = {}.compare_by_identity)
          return false if !expr || seen.key?(expr)

          seen[expr] = true
          case expr
          when Signal then expr.name.to_s == target.to_s
          when UnaryOp then references_signal?(expr.operand, target, seen)
          when BinaryOp
            references_signal?(expr.left, target, seen) || references_signal?(expr.right, target, seen)
          when Mux
            references_signal?(expr.condition, target, seen) ||
              references_signal?(expr.when_true, target, seen) || references_signal?(expr.when_false, target, seen)
          when Concat then expr.parts.any? { |part| references_signal?(part, target, seen) }
          when Slice then references_signal?(expr.base, target, seen)
          when Resize then references_signal?(expr.expr, target, seen)
          when Case
            references_signal?(expr.selector, target, seen) ||
              expr.cases.each_value.any? { |branch| references_signal?(branch, target, seen) } ||
              references_signal?(expr.default, target, seen)
          when MemoryRead then references_signal?(expr.addr, target, seen)
          else false
          end
        end

        class Expr
          attr_reader :width

          def initialize(width:)
            @width = width
          end
        end

        class Signal < Expr
          attr_reader :name

          def initialize(name:, width:)
            @name = name
            super(width: width)
          end
        end

        class Literal < Expr
          attr_reader :value

          def initialize(value:, width:)
            @value = value
            super(width: width)
          end
        end

        class UnaryOp < Expr
          attr_reader :op, :operand

          def initialize(op:, operand:, width:)
            @op = op
            @operand = operand
            super(width: width)
          end
        end

        class BinaryOp < Expr
          attr_reader :op, :left, :right

          def initialize(op:, left:, right:, width:)
            # A negative DSL literal requests a signed comparison. Resolve
            # that convention once for all serializers and execution targets.
            if (left.is_a?(Literal) && left.value.to_i.negative?) ||
               (right.is_a?(Literal) && right.value.to_i.negative?)
              op = SIGNED_PREDICATES.key(op.to_sym) || op
            end
            @op = op
            @left = left
            @right = right
            super(width: width)
          end

          SIGNED_PREDICATES = RHDL::DSL::Signed::PREDICATES
          SIGNED_OPS = RHDL::DSL::Signed::OPS

          # Unsigned operations use both operands at their common width. Only
          # narrow the result, so a wide divisor or shift count stays intact.
          # Explicit signed operators use the left operand's two's-complement width.
          def self.from_dsl(op:, left:, right:, width:)
            bits = SIGNED_OPS.include?(op) ? left.width : [left.width, right.width].max
            left = Resize.new(expr: left, width: bits) if left.width != bits
            right = Resize.new(expr: right, width: bits) if right.width != bits
            result_width = %i[/ % << >>].include?(op) ? [bits, width].max : width
            result = new(op: op, left: left, right: right, width: result_width)
            result_width == width ? result : Resize.new(expr: result, width: width)
          end

          def inverted_bit_signal
            return unless op == :^ && width == 1

            signal, mask = left.is_a?(Literal) ? [right, left] : [left, right]
            signal if signal.is_a?(Signal) && mask.is_a?(Literal) && mask.value.to_i.odd?
          end

          def signed?
            SIGNED_OPS.include?(op.to_sym)
          end

          # Lower to width-bounded unsigned operations for targets such as
          # gate synthesis which do not have a signed type.
          def lower_signed
            return self unless signed?

            bits = left.width
            operation = op.to_sym
            if (predicate = SIGNED_PREDICATES[operation])
              # Flipping the sign bit converts two's complement ordering to
              # unsigned ordering without changing either operand's width.
              sign_bit = Literal.new(value: 1 << (bits - 1), width: bits)
              biased = [left, right].map { |x| BinaryOp.new(op: :^, left: x, right: sign_bit, width: bits) }
              return BinaryOp.new(op: predicate, left: biased.first, right: biased.last, width: 1)
            end

            sign = ->(x) { Slice.new(base: x, range: (bits - 1)..(bits - 1), width: 1) }
            lhs_sign = sign.call(left)
            if operation == :'>>>'
              invert = ->(x) { UnaryOp.new(op: :~, operand: x, width: bits) }
              shift = ->(x) { BinaryOp.new(op: :>>, left: x, right: right, width: bits) }
              return Mux.new(condition: lhs_sign, when_true: invert.call(shift.call(invert.call(left))),
                             when_false: shift.call(left), width: bits)
            end

            # Signed division truncates toward zero. The remainder follows
            # the dividend's sign, including when the divisor is negative.
            change_sign = lambda do |x, negative|
              minus = BinaryOp.new(op: :-, left: Literal.new(value: 0, width: bits), right: x, width: bits)
              Mux.new(condition: negative, when_true: minus, when_false: x, width: bits)
            end
            rhs_sign = sign.call(right)
            magnitude = BinaryOp.new(op: operation == :divs ? :/ : :%, width: bits,
                                     left: change_sign.call(left, lhs_sign), right: change_sign.call(right, rhs_sign))
            negative = operation == :mods ? lhs_sign : BinaryOp.new(op: :^, left: lhs_sign, right: rhs_sign, width: 1)
            change_sign.call(magnitude, negative)
          end
        end

        class Mux < Expr
          attr_reader :condition, :when_true, :when_false

          def initialize(condition:, when_true:, when_false:, width:)
            # Ruby selects the true branch for any nonzero value. Both
            # comb.mux and gate-level muxes require a single select bit.
            if condition.width > 1
              zero = Literal.new(value: 0, width: condition.width)
              condition = BinaryOp.new(op: :!=, left: condition, right: zero, width: 1)
            end
            @condition = condition
            @when_true = when_true
            @when_false = when_false
            super(width: width)
          end

          # Process statements carry reset behavior for runtime consumers.
          # When the register itself owns the reset, expose just its data
          # input. Preserve enables and any unrelated synchronous clear.
          def without_reset_guard(reset_name:, active_low:, reset_value:)
            guard = condition
            if guard.is_a?(BinaryOp) && (inverted = guard.inverted_bit_signal)
              guard = inverted
              active_low = !active_low
            end
            return self unless guard.is_a?(Signal) && guard.name.to_s == reset_name.to_s

            clear = active_low ? when_false : when_true
            return self unless clear.is_a?(Literal) && clear.width == width
            return self unless ((clear.value.to_i ^ reset_value.to_i) & ((1 << width) - 1)).zero?

            active_low ? when_true : when_false
          end
        end

        class Concat < Expr
          attr_reader :parts

          def initialize(parts:, width:)
            @parts = parts
            super(width: width)
          end
        end

        class Slice < Expr
          attr_reader :base, :range

          def initialize(base:, range:, width:)
            @base = base
            @range = range
            super(width: width)
          end
        end

        class Resize < Expr
          attr_reader :expr

          def initialize(expr:, width:)
            @expr = expr
            super(width: width)
          end
        end

        class Case < Expr
          attr_reader :selector, :cases, :default

          def initialize(selector:, cases:, default:, width:)
            @selector = selector
            @cases = cases
            @default = default
            super(width: width)
          end
        end

        class Memory
          attr_reader :name, :depth, :width, :read_ports, :write_ports, :initial_data

          def initialize(name:, depth:, width:, read_ports: [], write_ports: [], initial_data: nil)
            @name = name
            @depth = depth
            @width = width
            @read_ports = read_ports
            @write_ports = write_ports
            @initial_data = initial_data
          end
        end

        class MemoryRead < Expr
          attr_reader :memory, :addr

          def initialize(memory:, addr:, width:)
            @memory = memory
            @addr = addr
            super(width: width)
          end
        end

        class MemoryWritePort
          attr_reader :memory, :clock, :addr, :data, :enable

          def initialize(memory:, clock:, addr:, data:, enable:)
            @memory = memory
            @clock = clock
            @addr = addr
            @data = data
            @enable = enable
          end
        end

        class MemorySyncReadPort
          attr_reader :memory, :clock, :addr, :data, :enable

          def initialize(memory:, clock:, addr:, data:, enable: nil)
            @memory = memory
            @clock = clock
            @addr = addr
            @data = data
            @enable = enable
          end
        end

        class Instance
          attr_reader :name, :module_name, :connections, :parameters

          def initialize(name:, module_name:, connections:, parameters: {})
            @name = name
            @module_name = module_name
            @connections = connections
            @parameters = parameters
          end
        end

        class PortConnection
          attr_reader :port_name, :signal, :direction, :width

          def initialize(port_name:, signal:, direction: :in, width: nil)
            @port_name = port_name
            @signal = signal
            @direction = direction
            @width = width
          end
        end
      end
    end
  end
end
