# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # Keep MLIR array values functional until they meet a clocked register.
      # A read on the same edge sees the pre-write word. Later writes to the
      # same word win in port order.
      module TypedMemory
        Inject = Struct.new(:base, :index, :data, :enable)
        Choice = Struct.new(:select, :yes, :no)
        private_constant :Inject, :Choice
        private

        def memory(op, words: nil)
          result = op.results.first
          unsupported(op, 'expected a one-dimensional integer memory') if result.element_width.zero?
          name = (@scope.storage[op] || op.attributes['rhdl.memory'] || op.attributes['name']).to_s
          name = "mem_#{result.id}" if name.empty?
          mem = IR::Memory.new(name: unique(name), width: result.element_width, depth: result.depth,
                               initial_data: words)
          @model.memories << mem
          @values[result.id] = mem
        end

        def declare_firmem(op)
          attrs = op.attributes
          read = integer(attrs.fetch('readLatency'))
          write = integer(attrs.fetch('writeLatency'))
          ruw = integer(attrs.fetch('ruw'))
          unless [0, 1].include?(read) && write == 1 && [0, 1].include?(ruw)
            unsupported(op, "unsupported read/write timing #{read}/#{write} ruw=#{ruw}")
          end
          unsupported(op, 'unbound memory initializer') if attrs.key?('init')
          @read_latencies[op.results.first.id] = read
          memory(op)
        end

        def firmem_write(op)
          ids = op.operands
          segments = op.attributes['operandSegmentSizes']
          masked = segments ? segments.last == 1 : ids.size > 5
          unsupported(op, 'masked writes') if masked
          unsupported(op, 'invalid write operands') unless [4, 5].include?(ids.size)

          mem, addr, clk = ids.take(3).map { |id| value(id) }
          enable = ids.size == 5 ? value(ids[3]) : one
          clock = materialize(clk, "#{mem.name}_clock")
          write_word(mem, clock, addr, value(ids.last), enable)
        end

        def firmem_read(op)
          id = op.results.first.id
          mem_id, addr_id, clk_id, enable_id = op.operands
          mem = value(mem_id)
          read = read_word(mem, value(addr_id))
          enable = value(enable_id) if enable_id
          if @read_latencies.fetch(mem_id).zero?
            return @values[id] = enable ? mux(enable, read, literal(0, mem.width)) : read
          end

          target = @values.fetch(id)
          clock = materialize(value(clk_id), "#{mem.name}_clock")
          next_word = enable ? mux(enable, read, target) : read
          @model.regs << IR::Reg.new(name: target.name, width: mem.width, initial_value: 0)
          stmt = IR::SeqAssign.new(target: target.name, expr: next_word)
          @model.processes << IR::Process.new(name: target.name, clock: clock, clocked: true, statements: [stmt])
          target
        end

        def literal(n, width)
          IR::Literal.new(value: n, width: width)
        end

        def one
          @one ||= literal(1, 1)
        end

        def unpack_words(bits, result)
          width = result.element_width
          mask = (1 << width) - 1
          Array.new(result.depth) { |i| (bits >> (width * i)) & mask }
        end

        def declare_array(op)
          preset = op.attributes['preset']
          words = unpack_words(integer(preset), op.results.first) if preset
          memory(op, words: words)
        end

        def array_expression(op)
          result = op.results.first
          args = op.operands.map { |id| value(id) }
          case op.name
          when 'hw.aggregate_constant'
            fields = op.attributes.fetch('fields')
            unsupported(op, 'invalid array constant') unless fields.size == result.depth
            memory(op, words: fields.reverse.map { |item| integer(item, result.element_width) })
          when 'hw.array_create' then args.reverse
          when 'hw.array_slice'
            array, base = args
            if base.is_a?(IR::Literal) && base.value + result.depth > array_depth(array)
              unsupported(op, 'array slice outside source')
            end
            Array.new(result.depth) do |i|
              addr = if base.is_a?(IR::Literal)
                       literal(base.value + i, base.width)
                     elsif i.zero?
                       base
                     else
                       IR::BinaryOp.new(op: :+, left: base, right: literal(i, base.width), width: base.width)
                     end
              read_word(array, addr)
            end
          when 'hw.array_concat' then args.reverse_each.flat_map { |arg| array_words(arg) }
          when 'hw.array_inject' then Inject.new(*args)
          when 'comb.mux' then array_choice(*args)
          when 'hw.bitcast'
            bits = args.first
            if bits.is_a?(IR::Literal)
              memory(op, words: unpack_words(bits.value, result))
            else
              width = result.element_width
              unsupported(op, 'non-integer bitcast') unless bits.is_a?(IR::Expr) && width.positive?
              Array.new(result.depth) do |i|
                IR::Slice.new(base: bits, range: (i * width)..((i + 1) * width - 1), width: width)
              end
            end
          else unsupported(op)
          end
        end

        # Preserve the common base of a conditional write. Passing the same
        # array down both mux arms would duplicate every earlier write.
        def array_choice(select, yes, no)
          return yes if yes.equal?(no)

          if yes.is_a?(Inject) && yes.base.equal?(no)
            return Inject.new(no, yes.index, yes.data, gate(yes.enable || one, select))
          end
          if no.is_a?(Inject) && no.base.equal?(yes)
            inverse = IR::UnaryOp.new(op: :~, operand: select, width: 1)
            return Inject.new(yes, no.index, no.data, gate(no.enable || one, inverse))
          end
          Choice.new(select, yes, no)
        end

        def read_word(array, address, seen = nil)
          return IR::MemoryRead.new(memory: array.name, addr: address, width: array.width) if array.is_a?(IR::Memory)

          seen ||= {}.compare_by_identity
          seen[array] ||= read_array_value(array, address, seen)
        end

        def read_array_value(array, address, seen)
          case array
          when Inject
            hit = IR::BinaryOp.new(op: :==, left: address, right: array.index, width: 1)
            hit = gate(hit, array.enable) if array.enable
            mux(hit, array.data, read_word(array.base, address, seen))
          when Choice
            mux(array.select, read_word(array.yes, address, seen), read_word(array.no, address, seen))
          when Array
            return array_word(array, address.value) if address.is_a?(IR::Literal)

            # One extra leaf covers all unused addresses with zero. Omit it
            # when the element count itself cannot fit in the index width.
            last = array.size
            last = (1 << address.width) - 1 if last.bit_length > address.width
            select_word(array, address, 0, last)
          else raise TypedView::Unsupported, "Unsupported array operand #{array.class}"
          end
        end

        def array_word(words, index)
          index.between?(0, words.size - 1) ? words[index] : literal(0, words.first.width)
        end

        # Split the unsigned index range in half without copying the table.
        def select_word(words, address, first, last)
          return array_word(words, first) if first == last

          middle = (first + last + 1) / 2
          lower = IR::BinaryOp.new(op: :<, left: address, right: literal(middle, address.width), width: 1)
          mux(lower, select_word(words, address, first, middle - 1), select_word(words, address, middle, last))
        end

        def array_depth(array)
          case array
          when IR::Memory then array.depth
          when Array then array.size
          when Inject then array_depth(array.base)
          when Choice then array_depth(array.yes)
          else raise TypedView::Unsupported, "Unsupported array source #{array.class}"
          end
        end

        def array_words(array)
          return array if array.is_a?(Array)

          depth = array_depth(array)
          bits = [(depth - 1).bit_length, 1].max
          Array.new(depth) { |i| read_word(array, literal(i, bits)) }
        end

        def pack_array(array, width)
          return array if array.is_a?(IR::Expr) && array.width == width

          IR::Concat.new(parts: array_words(array).reverse, width: width)
        end

        def array_register(op)
          unsupported(op, 'unhandled array control') unless op.operands.length == 2
          mem = @values.fetch(op.results.first.id)
          clock = materialize(value(op.operands.last), "#{mem.name}_clock")
          update_array(mem, clock, value(op.operands.first))
        end

        # A mux can also select two different chains with a common base.
        # Visit each array version once. Propagate path enables from the final
        # value to its sources, then emit writes in base-to-result order.
        def update_array(mem, clock, root)
          order = {}.compare_by_identity
          collect_updates(root, mem, order)
          enables = {}.compare_by_identity
          enables[root] = one
          order.keys.reverse_each do |expr|
            active = enables.fetch(expr)
            case expr
            when Inject
              merge_enable(enables, expr.base, active) unless expr.base.equal?(mem)
            when Choice
              inverse = IR::UnaryOp.new(op: :~, operand: expr.select, width: 1)
              merge_enable(enables, expr.yes, gate(active, expr.select)) unless expr.yes.equal?(mem)
              merge_enable(enables, expr.no, gate(active, inverse)) unless expr.no.equal?(mem)
            end
          end
          order.each_key do |expr|
            active = enables.fetch(expr)
            case expr
            when Choice then next
            when Inject
              active = gate(active, expr.enable) if expr.enable
              write_word(mem, clock, expr.index, expr.data, active)
            else
              # A whole-array transfer samples every source before any
              # writes, including delayed snapshots and array clears.
              bits = [(mem.depth - 1).bit_length, 1].max
              mem.depth.times do |i|
                addr = literal(i, bits)
                write_word(mem, clock, addr, read_word(expr, addr), active)
              end
            end
          end
        end

        def collect_updates(expr, mem, order)
          return if expr.equal?(mem) || order.key?(expr)

          case expr
          when Inject then collect_updates(expr.base, mem, order)
          when Choice
            collect_updates(expr.yes, mem, order)
            collect_updates(expr.no, mem, order)
          end
          order[expr] = true
        end

        def merge_enable(enables, expr, active)
          previous = enables[expr]
          return if previous.equal?(active) || previous.equal?(one)

          if previous && !active.equal?(one)
            combined = IR::BinaryOp.new(op: :|, left: previous, right: active, width: 1)
            wire = net('array_enable', 1)
            drive(wire.name, combined)
            active = wire
          end
          enables[expr] = active
        end

        def gate(a, b)
          return b if a.equal?(one)

          IR::BinaryOp.new(op: :&, left: a, right: b, width: 1)
        end

        def write_word(mem, clock, addr, data, enable)
          @model.write_ports << IR::MemoryWritePort.new(memory: mem.name, clock: clock, addr: addr,
                                                       data: data, enable: enable)
        end
      end
    end
  end
end
