# frozen_string_literal: true

module RHDL
  module CLI
    module Tasks
      module GameBoySchedule
        # Small unsigned expression graph for the operations in Verilator's
        # flattened DMG design. Interning makes equality a reference check and
        # lets a clocked block share each combinational result.
        class Logic
          class Node
            attr_reader :id, :op, :width, :args, :value

            def initialize(id, op, width, args, value)
              @id = id
              @op = op
              @width = width
              @args = args.freeze
              @value = value
            end

            def constant
              @value if @op == :const
            end
          end

          BINARY = { add: :+, sub: :-, mul: :*, and: :&, or: :|, xor: :^, logand: :&,
                     shiftl: :<<, shiftr: :>>, eq: :==, neq: :!=, lt: :<, gt: :>, gte: :>= }.freeze
          UNARY = %i[not negate extend redor redand].freeze
          OTHER = %i[cond concat sel arraysel replicate].freeze

          def initialize
            @nodes = {}
          end

          def literal(width, value)
            intern(:const, width, [], value & ((1 << width) - 1))
          end

          def signal(name, width)
            intern(:signal, width, [], name)
          end

          # A bound value computed by the scheduler, e.g. a captured address.
          def local(name, width)
            intern(:local, width, [], name)
          end

          def apply(op, width, *args)
            unless BINARY.key?(op) || UNARY.include?(op) || OTHER.include?(op)
              raise "Unsupported Verilator operation #{op}"
            end

            if op == :logand && (width != 1 || !args.all? { |n| n.width == 1 })
              raise 'Expected one-bit operands for Verilator LOGAND'
            end
            fold(op, width, *args) || intern(op, width, args)
          end

          # Partial evaluation under checked conditions. Values in the input
          # graph always denote the state *before* the edge.
          def bind(outputs, assumptions)
            memo = assumptions.to_h do |node, value|
              [node, value.is_a?(Integer) ? literal(node.width, value) : value]
            end
            outputs.transform_values { |node| replace(node, memo) }
          end

          private

          def intern(op, width, args, value = nil)
            @nodes[[op, width, args, value]] ||= Node.new(@nodes.size, op, width, args, value)
          end

          def replace(node, memo)
            memo[node] ||= if node.args.empty?
                             node
                           else
                             args = node.args.map { |arg| replace(arg, memo) }
                             args == node.args ? node : apply(node.op, node.width, *args)
                           end
          end

          def fold(op, width, left, right = nil, other = nil)
            a = left.constant
            b = right&.constant
            mask = (1 << width) - 1
            if BINARY.key?(op) && a && b
              return literal(width, 0) if %i[shiftl shiftr].include?(op) && b >= [width, left.width].max

              result = a.public_send(BINARY.fetch(op), b)
              return literal(width, result.is_a?(Integer) ? result : (result ? 1 : 0))
            end

            case op
            when :cond
              return a.zero? ? other : right if a
              return right if right == other
              return left if width == 1 && b == 1 && other.constant == 0
              return apply(:not, 1, left) if width == 1 && b == 0 && other.constant == 1
            when :not
              return literal(width, ~a) if a
              return left.args.first if left.op == :not
            when :negate
              return literal(width, -a) if a
            when :extend
              return literal(width, a) if a
              return left if width == left.width
            when :redor, :redand
              return literal(1, (op == :redor ? a.positive? : a == (1 << left.width) - 1) ? 1 : 0) if a
            when :replicate
              return literal(width, a * (mask / ((1 << left.width) - 1))) if a
              return left if b == 1
            when :concat
              return literal(width, (a << right.width) | b) if a && b
              return apply(:extend, width, right) if a == 0
            when :sel
              return slice(width, left, right, other) if b
            when :and, :logand
              return literal(width, 0) if a == 0 || b == 0
              return right if a == mask || left == right
              return left if b == mask
            when :or, :xor, :add, :sub
              return right if a == 0 && op != :sub
              return left if b == 0
              return literal(width, mask) if op == :or && (a == mask || b == mask)
            when :eq, :neq
              if left.width == 1 && right.width == 1
                return (a == 1) == (op == :eq) ? right : apply(:not, 1, right) if a
                return (b == 1) == (op == :eq) ? left : apply(:not, 1, left) if b
              end
            end
            nil
          end

          def slice(width, source, base, count)
            pos = base.constant
            return literal(width, source.constant >> pos) if source.constant
            return source if pos.zero? && width == source.width

            high, low = source.args
            if source.op == :sel && low.constant
              return apply(:sel, width, high, literal(32, pos + low.constant), count)
            elsif source.op == :concat
              return apply(:sel, width, low, base, count) if pos + width <= low.width
              return apply(:sel, width, high, literal(32, pos - low.width), count) if pos >= low.width
            end
            nil
          end
        end
      end
    end
  end
end
