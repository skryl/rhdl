# frozen_string_literal: true

require_relative 'logic'

module RHDL
  module CLI
    module Tasks
      module GameBoySchedule
        # Read Verilator's flattened tree, including the actual sequential
        # blocks. Model initialization, aliases and reset still run in eval().
        # This pass only describes a positive edge with stable DMG mode pins.
        class Design
          INPUTS = { 'reset' => 0, 'clk_sys' => 1, 'speedup' => 1, 'is_gbc' => 0, 'is_sgb' => 0 }.freeze
          LIVE_INPUTS = %w[cart_do boot_rom_do joystick].freeze
          OPERANDS = {
            cond: %w[condp thenp elsep], arraysel: %w[fromp bitp], sel: %w[fromp lsbp widthp],
            replicate: %w[srcp countp]
          }.freeze
          Write = Struct.new(:enable, :index, :data, :packed)
          attr_reader :logic, :updates, :writes, :resets, :fields

          def initialize(tree, header)
            @logic = Logic.new
            @fields = header.scan(/\b(\w+)(?:;|,\d+,\d+\);)/).flatten.to_h { |name| [name, true] }
            @types = one_type(tree.fetch('miscsp'), 'TYPETABLE').fetch('typesp').to_h { |t| [t.fetch('addr'), t] }
            @widths = {}
            root = one_type(tree.fetch('modulesp'), 'MODULE')
            raise 'Expected flattened Verilator netlist' unless root.fetch('name') == '$root'

            items = root.fetch('stmtsp')
            @variables = items.select { |n| n.fetch('type') == 'VAR' }.to_h { |n| [n.fetch('name'), n] }
            @signals = {}
            @wires = {}
            @registers = {}
            @writes = {}
            @packed = {}
            @resets = {}
            blocks = one(one_type(items, 'TOPSCOPE'), 'scopep').fetch('blocksp')
            blocks.each do |block|
              case block.fetch('type')
              when 'ASSIGNW' then @wires[ref(block, 'lhsp')] = one(block, 'rhsp')
              when 'ASSIGNALIAS', 'INITIAL' then next
              when 'ALWAYS' then read_block(block)
              else raise "Unsupported Verilator block #{block['type']}"
              end
            end
            resolve
          rescue KeyError => e
            raise "Incompatible Verilator JSON (expected 5.032): #{e.message}"
          end

          def field(name)
            key = name.gsub('.', '__DOT__')
            raise "Missing compiled Verilator field #{key}" unless @fields.key?(key)

            key
          end

          def enabled_source(name, bits)
            value = @updates.fetch(name)
            gate, source, hold = value.args
            unless value.op == :cond && value.width == bits && gate.width == 1 &&
                   source.width == bits && hold == signal(name)
              raise "Expected gated #{bits}-bit read of #{name}"
            end

            source
          end

          def array_size(name)
            type = @types.fetch(@variables.fetch(name).fetch('dtypep'))
            range = /\A\[0:(\d+)\]\z/.match(type.fetch('declRange'))
            raise "Unsupported Verilator RAM #{name}" unless type['type'] == 'UNPACKARRAYDTYPE' && range

            range[1].to_i + 1
          end

          def signal(name)
            raise 'Combinational use of the DMG clock is unsupported' if name == 'clk_sys'
            return @signals[name] if @signals.key?(name)

            @signals[name] = if INPUTS.key?(name)
                               @logic.literal(1, INPUTS.fetch(name))
                             elsif @wires.key?(name)
                               expression(@wires.fetch(name))
                             elsif @registers.key?(name) || @writes.key?(name) || LIVE_INPUTS.include?(name)
                               field(name)
                               @logic.signal(name, width(@variables.fetch(name)))
                             else
                               raise "Unknown Verilator signal #{name}"
                             end
          end

          private

          def one_type(nodes, type)
            matches = nodes.select { |n| n.fetch('type') == type }
            raise "Expected one #{type} in flattened Verilator tree" unless matches.one?

            matches.first
          end

          def one(node, key)
            children = node.fetch(key)
            raise "Expected one Verilator #{key} child" unless children.size == 1

            children.first
          end

          def ref(node, key)
            child = one(node, key)
            raise "Expected Verilator signal for #{key}" unless child.fetch('type') == 'VARREF'

            child.fetch('name')
          end

          def number(node)
            match = /\A\d+'s?h([a-f0-9]+)\z/i.match(node.fetch('name'))
            raise "Unsupported Verilator literal #{node['name']}" unless match

            match[1].to_i(16)
          end

          def width(node)
            id = node.fetch('dtypep')
            @widths[id] ||= begin
              type = @types.fetch(id)
              case type.fetch('type')
              when 'BASICDTYPE'
                range = type.fetch('range', '0:0')
                raise "Unsupported Verilator range #{range}" unless /\A\d+:0\z/.match?(range)
                range.to_i + 1
              when 'UNPACKARRAYDTYPE', 'PACKARRAYDTYPE'
                size = width('dtypep' => type.fetch('refDTypep'))
                if type['type'] == 'PACKARRAYDTYPE'
                  range = one(type, 'rangep')
                  raise 'Unsupported packed array alignment' unless number(one(range, 'rightp')).zero?
                  size *= number(one(range, 'leftp')) + 1
                end
                size
              else raise "Unsupported Verilator data type #{type['type']}"
              end
            end
          end

          def expression(node)
            op = node.fetch('type').downcase.to_sym
            return signal(node.fetch('name')) if op == :varref
            return @logic.literal(width(node), number(node)) if op == :const

            keys = OPERANDS[op] || if Logic::UNARY.include?(op)
                                     %w[lhsp]
                                   elsif Logic::BINARY.key?(op) || op == :concat
                                     %w[lhsp rhsp]
                                   else
                                     raise "Unsupported Verilator operation #{op}"
                                   end
            @logic.apply(op, width(node), *keys.map { |key| expression(one(node, key)) })
          end

          # Packed memory writes appear as a combinational copy with one
          # byte replaced and a separate enabled, clocked assignment.
          def packed_write(body)
            copy, store = body
            raise 'Unsupported combinational Verilator block' unless body.map { |n| n['type'] } == %w[ASSIGN ASSIGN]
            dest = one(store, 'lhsp')
            unless dest['type'] == 'SEL' && ref(copy, 'lhsp') == ref(dest, 'fromp') && number(one(dest, 'widthp')) == 8
              raise 'Expected a byte write to packed Verilator memory'
            end

            name = ref(copy, 'rhsp')
            raise "Multiple packed memory writers to #{name}" if @packed.key?(name)

            @packed[name] = [ref(copy, 'lhsp'), one(dest, 'lsbp'), one(store, 'rhsp')]
          end

          def read_block(block)
            body = block.fetch('stmtsp')
            return packed_write(body) if block.fetch('sensesp').empty?

            edges = one(block, 'sensesp').fetch('sensesp')
            names = edges.map { |edge| ref(edge, 'sensp') }
            unless names.first == 'clk_sys' && names.size <= 2 && edges.all? { |e| e['edgeType'] == 'POS' }
              raise 'Expected clk_sys positive edge and optional positive edge reset'
            end

            reset = names[1]
            defaults = {}
            if body.first&.fetch('type') == 'IF'
              branch = one(block, 'stmtsp')
              guard = ref(branch, 'condp')
              if branch.fetch('elsesp').empty?
                assign = one(branch, 'thensp')
                dest = one(assign, 'lhsp')
                unless !reset && assign['type'] == 'ASSIGNDLY' && dest['type'] == 'ARRAYSEL'
                  raise 'Unsupported conditional Verilator assignment'
                end
                name = ref(dest, 'fromp')
                check_writer(name)
                @writes[name] = Write.new(guard, one(dest, 'bitp'), one(assign, 'rhsp'), false)
                return
              end
              raise 'Unexpected Verilator reset' unless guard == reset

              defaults = branch.fetch('thensp').to_h { |n| assignment(n) }
              body = branch.fetch('elsesp')
            end
            body.each do |statement|
              name, value = assignment(statement)
              check_writer(name)
              if @packed.key?(name)
                temp, index, data = @packed.fetch(name)
                unless value['type'] == 'COND' && ref(value, 'thenp') == temp && ref(value, 'elsep') == name
                  raise "Unexpected packed Verilator memory update for #{name}"
                end
                @writes[name] = Write.new(one(value, 'condp'), index, data, true)
              else
                @registers[name] = [value, reset, defaults.delete(name)]
              end
            end
            raise 'Unmatched Verilator reset assignments' unless defaults.empty?
          end

          def check_writer(name)
            raise "Multiple Verilator writers to #{name}" if @registers.key?(name) || @writes.key?(name)
          end

          def assignment(statement)
            raise "Unsupported clocked statement #{statement['type']}" unless statement['type'] == 'ASSIGNDLY'

            [ref(statement, 'lhsp'), one(statement, 'rhsp')]
          end

          def resolve
            @updates = {}
            @registers.each do |name, (raw, reset, default)|
              # Verilator eliminates registers with no consumers. Any use of
              # such a field by a live expression is rejected by signal().
              next unless @fields.key?(name.gsub('.', '__DOT__'))

              value = expression(raw)
              raise "Verilator width mismatch for #{name}" unless signal(name).width == value.width
              if reset && reset != 'reset'
                initial = expression(default)
                raise "Nonconstant asynchronous reset for #{name}" unless initial.constant

                (@resets[reset] ||= {})[name] = initial
                value = @logic.apply(:cond, value.width, signal(reset), initial, value)
              end
              @updates[name] = value unless value == signal(name)
            end
            @writes.transform_values! do |w|
              enable = w.packed ? expression(w.enable) : signal(w.enable)
              data = expression(w.data)
              raise 'Expected an enabled byte write' unless enable.width == 1 && data.width == 8

              Write.new(enable, expression(w.index), data, w.packed)
            end
          end
        end
      end
    end
  end
end
