# frozen_string_literal: true

require_relative 'design'

module RHDL
  module CLI
    module Tasks
      module GameBoySchedule
        # A C++ lexical scope. Child blocks can reuse the parent's temporaries
        # but cannot make their own values visible to a sibling or later edge.
        class Emitter
          attr_reader :lines

          def initialize(design, prefix = 'v', computed = {})
            @design = design
            @prefix = prefix
            @computed = computed
            @lines = []
          end

          def branch(prefix)
            self.class.new(@design, prefix, @computed.dup)
          end

          def field(name)
            "r.#{@design.field(name)}"
          end

          def emit(node)
            return @computed.fetch(node) if @computed.key?(node)

            bits = node.width
            raise "Unsupported wide Verilator expression (#{bits} bits)" if bits > 64

            case node.op
            when :const then number(node.value, bits)
            when :signal then "#{unsigned(bits)}(#{field(node.value)})"
            else
              tmp = "#{@prefix}#{node.id}"
              @lines << "const auto #{tmp} = #{node.op == :local ? node.value : expression(node)};"
              @computed[node] = tmp
            end
          end

          # Nonblocking assignments: emit expressions in the current scope,
          # returning their stores to be committed together after all reads.
          def capture(updates)
            updates.map do |name, value|
              expr = emit(value)
              if value.op == :signal
                @lines << "const auto copy_#{@design.field(name)} = #{expr};"
                expr = "copy_#{@design.field(name)}"
              end
              "#{field(name)} = #{expr};"
            end
          end

          def memory_writes(known = {})
            @design.writes.filter_map do |name, write|
              values = { enable: write.enable, index: write.index, data: write.data }
              values = @design.logic.bind(values, known) unless known.empty?
              next if values[:enable].constant == 0

              target = memory(name, values[:index], write.packed)
              test = emit(values[:enable])
              data = emit(values[:data])
              block_given? ? yield(test, target, data) : "if (#{test}) #{target} = #{data};"
            end
          end

          private

          def unsigned(bits)
            bits > 32 ? 'uint64_t' : 'uint32_t'
          end

          def number(value, bits)
            "0x#{value.to_s(16)}#{bits > 32 ? 'ULL' : 'U'}"
          end

          def mask(expr, bits)
            return "(#{expr})" if [32, 64].include?(bits)

            "((#{expr}) & #{number((1 << bits) - 1, bits)})"
          end

          def expression(node)
            op = node.op
            bits = node.width
            left, right = node.args
            return "uint32_t(#{memory(left.value, right, false)})" if op == :arraysel
            if op == :sel && left.width > 64
              return mask("uint32_t(#{memory(left.value, right, true)})", bits) if left.op == :signal && bits <= 8

              return table_read(left, right, bits)
            end

            a, b, c = node.args.map { |arg| emit(arg) }
            case op
            when :cond then "(#{a} ? #{b} : #{c})"
            when :concat then "((#{unsigned(bits)}(#{a}) << #{right.width}) | #{b})"
            when :extend then "#{unsigned(bits)}(#{a})"
            when :sel then shift(a, b, '>>', left.width, bits)
            when :shiftr, :shiftl then shift(a, b, Logic::BINARY.fetch(op), left.width, bits)
            when :not then mask("~#{a}", bits)
            when :negate then mask("-#{a}", bits)
            when :replicate
              factor = ((1 << bits) - 1) / ((1 << left.width) - 1)
              "(#{a} * #{number(factor, bits)})"
            when :redor then "uint32_t(#{a} != 0U)"
            when :redand then "uint32_t(#{a} == #{number((1 << left.width) - 1, left.width)})"
            when :eq, :neq, :lt, :gte, :gt then "uint32_t(#{a} #{Logic::BINARY.fetch(op)} #{b})"
            else mask("#{a} #{Logic::BINARY.fetch(op)} #{b}", bits)
            end
          end

          def shift(a, b, op, from, bits)
            size = [from, bits].max > 32 ? 64 : 32
            mask("#{b} < #{size}U ? #{unsigned(size)}(#{a}) #{op} (#{b} & #{size - 1}U) : 0U", bits)
          end

          # The byte arrays are native Verilator objects. For packed storage
          # the selector is a bit offset in little-endian WASM. Verify both
          # bounds and alignment statically before indexing either layout.
          def memory(name, index, packed)
            addr = emit(index)
            if packed
              shifted = index
              shifted = shifted.args.first if shifted.op == :sel && shifted.args[1].constant == 0
              unless shifted.op == :shiftl && shifted.args[1].constant == 3 &&
                     (1 << index.width) <= @design.signal(name).width
                raise "Unsupported packed byte offset for #{name}"
              end
              "reinterpret_cast<uint8_t*>(&#{field(name)})[#{addr} >> 3]"
            else
              raise "Unbounded array offset for #{name}" unless (1 << index.width) <= @design.array_size(name)

              "#{field(name)}[#{addr}]"
            end
          end

          # A variable slice of a wide concatenation is a multiplexer. Split
          # into sixteen lanes (bytes or sprite records) and keep a zero high
          # lane so even a slice at the end of the vector has a safe neighbor.
          def table_read(source, index, bits)
            step = source.width / 16
            unless [8, 27].include?(step) && source.width == step * 16 && bits <= 16
              raise "Unsupported wide Verilator selector (#{source.width} bits)"
            end
            table = @computed[source] ||= begin
              name = "table_#{@prefix}#{source.id}"
              values = lanes(source, step)
              raise 'Expected sixteen mux lanes' unless values.size == 16

              @lines << "const uint32_t #{name}[] = {#{values.join(', ')}, 0U, 0U};"
              name
            end
            pos = emit(index)
            slot = "(#{pos} / #{step}U)"
            pair = "#{table}[#{slot}] | (uint64_t(#{table}[#{slot} + 1]) << #{step})"
            pair += " | (uint64_t(#{table}[#{slot} + 2]) << 16)" if step == 8 && bits > step
            expr = "uint32_t((#{pair}) >> (#{pos} % #{step}U))"
            "(#{pos} < #{source.width}U ? #{mask(expr, bits)} : 0U)"
          end

          def lanes(node, step)
            high, low = node.args
            return lanes(low, step) + lanes(high, step) if node.op == :concat
            if node.op == :extend && node.width > 64
              return lanes(high, step) + lanes(@design.logic.literal(node.width - high.width, 0), step)
            end

            raise 'Misaligned wide Verilator mux' unless (node.width % step).zero?

            logic = @design.logic
            (0...node.width).step(step).map do |pos|
              emit(logic.apply(:sel, step, node, logic.literal(32, pos), logic.literal(32, step)))
            end
          end
        end
      end
    end
  end
end
