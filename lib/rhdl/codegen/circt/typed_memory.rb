# frozen_string_literal: true

module RHDL
  module Codegen
    module CIRCT
      # Keep MLIR array values functional until they meet a clocked register.
      # A read on the same edge sees the pre-write word. Later writes to the
      # same word win in port order.
      module TypedMemory
        Inject = Struct.new(:base, :index, :data)
        Choice = Struct.new(:select, :yes, :no)
        private_constant :Inject, :Choice
        private

        def memory(op, words: nil)
          result = op.results.first
          unsupported(op, 'expected a one-dimensional integer memory') if result.element_width.zero?
          name = (op.attributes['rhdl.memory'] || op.attributes['name']).to_s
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
          when 'comb.mux' then Choice.new(*args)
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

        def read_word(array, address)
          case array
          when IR::Memory
            IR::MemoryRead.new(memory: array.name, addr: address, width: array.width)
          when Inject
            hit = IR::BinaryOp.new(op: :==, left: address, right: array.index, width: 1)
            mux(hit, array.data, read_word(array.base, address))
          when Choice
            mux(array.select, read_word(array.yes, address), read_word(array.no, address))
          when Array
            return array.fetch(address.value) if address.is_a?(IR::Literal)

            array.each_with_index.reduce(literal(0, array.first.width)) do |fallback, (word, index)|
              select = IR::BinaryOp.new(op: :==, left: address, right: literal(index, address.width), width: 1)
              mux(select, word, fallback)
            end
          else raise TypedView::Unsupported, "Unsupported array operand #{array.class}"
          end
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
          update_array(mem, clock, value(op.operands.first), one)
        end

        def update_array(mem, clock, expr, enable)
          return if expr.equal?(mem)

          case expr
          when Inject
            update_array(mem, clock, expr.base, enable)
            write_word(mem, clock, expr.index, expr.data, enable)
          when Choice
            inverse = IR::UnaryOp.new(op: :~, operand: expr.select, width: 1)
            update_array(mem, clock, expr.yes, gate(enable, expr.select))
            update_array(mem, clock, expr.no, gate(enable, inverse))
          else
            # A whole-array transfer samples every source before committing
            # any writes, including for delayed snapshots and array clears.
            bits = [(mem.depth - 1).bit_length, 1].max
            mem.depth.times do |i|
              addr = literal(i, bits)
              write_word(mem, clock, addr, read_word(expr, addr), enable)
            end
          end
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
