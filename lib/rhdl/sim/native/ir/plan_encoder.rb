# frozen_string_literal: true

module RHDL
  module Sim
    module Native
      module IR
        # Emit the private ABI read by common/runtime_plan.rs. Expression IDs
        # are postorder indices. A shared operand occupies just one record.
        class PlanEncoder
          Nodes = RHDL::Codegen::CIRCT::IR

          def encode(model)
            @bytes = String.new(encoding: Encoding::BINARY)
            @ids = {}.compare_by_identity
            @records = []
            text(model.name)
            list(model.ports) { |p| signal(p); word(p.direction.to_s == 'out' ? 1 : 0) }
            list(model.nets) { |net| signal(net) }
            list(model.regs) { |reg| signal(reg); text(reg.startup_value || 0) }
            model.assigns.each { |a| reference(a.expr) }
            model.processes.each { |p| p.statements.each { |s| reference(s.expr) } }
            model.write_ports.each { |p| [p.addr, p.data, p.enable].each { |e| reference(e) } }
            list(@records) { |record| expression(*record) }
            list(model.assigns) { |a| text(a.target); word(@ids.fetch(a.expr)) }
            word(model.processes.sum { |p| p.statements.size })
            model.processes.each do |process|
              process.statements.each { |stmt| state(process, stmt) }
            end
            list(model.memories) do |mem|
              signal(mem)
              word(mem.depth)
              list(Array(mem.initial_data)) { |value| text(value) }
            end
            list(model.write_ports) do |port|
              text(port.memory)
              text(port.clock)
              [port.addr, port.data, port.enable].each { |e| word(@ids.fetch(e)) }
            end
            @bytes
          end

          private

          def word(n)
            raise ArgumentError, "Invalid Rust plan field #{n.inspect}" unless n.is_a?(Integer) && n.between?(0, 0xffff_ffff)

            @bytes << [n].pack('V')
          end

          def text(value)
            str = value.to_s.b
            word(str.bytesize)
            @bytes << str
          end

          def list(items)
            word(items.length)
            items.each { |item| yield item }
          end

          def signal(item)
            text(item.name)
            word(item.width)
          end

          def state(process, stmt)
            text(stmt.target)
            text(process.clock)
            word(@ids.fetch(stmt.expr))
            if process.reset && process.reset_kind.to_sym == :async
              word(process.reset_active_low ? 2 : 1)
              text(process.reset)
              text(process.reset_values.fetch(stmt.target.to_s))
            else
              word(0)
            end
          end

          def reference(expr)
            return @ids.fetch(expr) if @ids.key?(expr)

            if expr.is_a?(Nodes::BinaryOp) && expr.signed?
              return @ids[expr] = reference(expr.lower_signed)
            end
            operands = case expr
                       when Nodes::UnaryOp then [expr.operand]
                       when Nodes::BinaryOp then [expr.left, expr.right]
                       when Nodes::Mux then [expr.condition, expr.when_true, expr.when_false]
                       when Nodes::Slice then [expr.base]
                       when Nodes::Concat then expr.parts
                       when Nodes::Resize then [expr.expr]
                       when Nodes::MemoryRead then [expr.addr]
                       when Nodes::Signal, Nodes::Literal then []
                       else raise ArgumentError, "Unsupported Rust plan expression #{expr.class}"
                       end
            inputs = operands.map { |part| reference(part) }
            @records << [expr, inputs]
            @ids[expr] = @records.length - 1
          end

          TAGS = [Nodes::Signal, Nodes::Literal, Nodes::UnaryOp, Nodes::BinaryOp, Nodes::Mux,
                  Nodes::Slice, Nodes::Concat, Nodes::Resize, Nodes::MemoryRead].each_with_index.to_h.freeze

          def expression(expr, inputs)
            word(TAGS.fetch(expr.class))
            word(expr.width)
            case expr
            when Nodes::Signal then text(expr.name)
            when Nodes::Literal then text(expr.value)
            when Nodes::UnaryOp, Nodes::BinaryOp then text(expr.op)
            when Nodes::Concat then word(inputs.size)
            when Nodes::MemoryRead then text(expr.memory)
            end
            inputs.each { |id| word(id) }
            word(expr.range.begin) if expr.is_a?(Nodes::Slice)
          end
        end
        private_constant :PlanEncoder
      end
    end
  end
end
