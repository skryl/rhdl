# frozen_string_literal: true

require_relative 'ir'
require_relative 'typed_memory'

module RHDL
  module Codegen
    module CIRCT
      # Resolve the verified SSA use-def graph by value identity. There are no
      # SSA names to reconstruct from assembly. Registers and instance outputs
      # bind before their operands, allowing legal feedback through state.
      class TypedView
        include TypedMemory
        BINARY = {
          'comb.add' => :+, 'comb.sub' => :-, 'comb.mul' => :*, 'comb.divu' => :/,
          'comb.divs' => :divs, 'comb.modu' => :%, 'comb.mods' => :mods,
          'comb.and' => :&, 'comb.or' => :|, 'comb.xor' => :^, 'comb.shl' => :<<,
          'comb.shru' => :>>, 'comb.shrs' => :'>>>'
        }.freeze
        PREDICATES = %i[== != slt sle sgt sge < <= > >= == !=].freeze
        REGISTERS = %w[seq.compreg seq.compreg.ce seq.firreg].freeze
        class Unsupported < ArgumentError
          attr_reader :operation

          def initialize(message, operation: nil)
            @operation = operation
            super(message)
          end
        end

        def self.lower(design, prefix: '')
          new(design.execution_hierarchy, design.top_name, prefix: prefix, probes: true).build
        end

        def initialize(hierarchy, name, prefix: '', model: nil, local: false, hints: {}, probes: false)
          @local = local
          @probes = probes
          @hierarchy = hierarchy
          @mod = hierarchy.fetch(name)
          @prefix = prefix
          @model = model || IR::ModuleOp.new(name: name, ports: [], nets: [], regs: [], assigns: [],
                                            processes: [], instances: [], memories: [], write_ports: [],
                                            parameters: @mod.attributes.fetch('parameters', {}))
          @values = {}
          @producers = {}
          @active = {}
          @slices = {}
          @holds = {}
          @outputs = []
          @names = {}
          @children = {}
          @read_latencies = {}
          @hints = {}.compare_by_identity
          @mod.operations.each_with_index do |op, i|
            @hints[op] = hints["#{name}/#{i}"] unless hints.empty?
            op.results.each { |result| @producers[result.id] = op }
          end
        end

        def build
          output = @mod.operations.find { |op| op.name == 'hw.output' }
          declare_ports(output&.operands || [])
          @mod.operations.each { |op| declare_firmem(op) if op.name == 'seq.firmem' }
          @mod.operations.each { |op| declare(op) }
          # Graph regions allow forward references. Start at the observed
          # outputs so that a mux hold retains the final value of the bus,
          # including reset priority and later partial assignments.
          output&.operands&.each { |id| value(id) }
          @mod.operations.each do |op|
            case op.name
            when *REGISTERS
              op.results.first.depth.positive? ? array_register(op) : register(op)
            when 'seq.firmem' then next
            when 'seq.firmem.write_port' then firmem_write(op)
            when 'seq.firmem.read_port' then firmem_read(op)
            when 'hw.instance' then instance(op)
            when 'hw.output'
              @outputs.zip(op.operands).each do |signal, id|
                source = value(id)
                drive(signal.name, source) unless source.equal?(signal)
              end
            when 'dbg.variable', 'dbg.scope' then next
            else
              unsupported(op) if op.results.empty?
              op.results.each { |result| value(result.id) }
            end
          end
          expose_probes if @probes
          @model
        end

        private

        # The generated register can have a suffix to keep it distinct from
        # its output port. Bind public probe names after resolving the circuit
        # so they never affect how data, clocks or resets are connected.
        def probe_label(op)
          names = op.origins.map(&:name).uniq
          return unless names.one? && names.first.match?(/\Arhdl\.[a-zA-Z_][a-zA-Z0-9_]*\z/)

          names.first.delete_prefix('rhdl.')
        end

        def expose_probes
          named = {}
          @mod.operations.each do |op|
            next unless op.results.one?

            label = probe_label(op)
            next if !label || @names.key?("#{@prefix}#{label}")

            named[label] = named.key?(label) ? nil : @values[op.results.first.id]
          end
          named.each do |label, expr|
            next unless expr.is_a?(IR::Expr)

            target = net(label, expr.width)
            drive(target.name, expr)
          end
        end

        def unsupported(op, reason = 'unsupported operation')
          raise Unsupported.new("#{@mod.name} #{op.name} at #{op.location} (#{reason})", operation: op.name)
        end

        # A flattened child's registered output can be the storage slot
        # itself. A separate net here would overwrite debugger and boot-ROM
        # writes to the public pin on the next settle. Require direct SSA
        # identity so that a muxed, sliced or inverted output stays a wire.
        def state_output?(port, id)
          return false unless @probes && !@prefix.empty? && port.direction == :out
          return false if @values.key?(id) # A second output aliases the same register.

          op = @producers[id]
          return false unless op && REGISTERS.include?(op.name) && op.results.first.depth.zero?

          name = op.attributes['name']
          name == port.name || name == "#{port.name}_q"
        end

        def declare_ports(output_ids)
          input = 0
          @mod.ports.each do |port|
            name = unique(port.name)
            raise Unsupported, "Unsupported port type #{port.type} on #{name}" if port.width.zero?

            signal = IR::Signal.new(name: name, width: port.width)
            id = output_ids[@outputs.length]
            if state_output?(port, id)
              @values[id] = signal
            elsif @prefix.empty?
              @model.ports << IR::Port.new(name: name, direction: port.direction, width: port.width)
            else
              @model.nets << IR::Net.new(name: name, width: port.width)
            end
            if port.direction == :in
              @values[input] = signal
              input += 1
            else
              @outputs << signal
            end
          end
        end

        def unique(base)
          name = "#{@prefix}#{base}"
          suffix = 1
          suffix += 1 while @names.key?(suffix == 1 ? name : "#{name}_#{suffix}")
          name = "#{name}_#{suffix}" if suffix > 1
          @names[name] = true
          name
        end

        def declare(op)
          result = op.results.first
          case op.name
          when 'seq.firmem.read_port'
            if @read_latencies[op.operands.first] == 1
              @values[result.id] = IR::Signal.new(name: unique("read_#{result.id}"), width: result.width)
            end
          when *REGISTERS
            return declare_array(op) if result.depth.positive?
            return if @values.key?(result.id)

            name = op.attributes['name'].to_s
            name = "reg_#{result.id}" if name.empty?
            # A generated private register can be observed before the first
            # evaluate after reset. Give the storage its source name instead
            # of exposing a combinational copy that still contains zero.
            source = probe_label(op)
            if source && name == "#{source}_q" && !@names.key?("#{@prefix}#{source}")
              name = source
            end
            @values[result.id] = IR::Signal.new(name: unique(name), width: result.width)
          when 'hw.instance'
            child = @hierarchy.fetch(op.attributes.fetch('moduleName'))
            path = "#{@prefix}#{op.attributes.fetch('instanceName')}__"
            @children[op] = [child, path]
            child.ports.select { |p| p.direction == :out }.zip(op.results).each do |port, output|
              @values[output.id] = if @local
                                     net("#{op.attributes.fetch('instanceName')}.#{port.name}", port.width)
                                   else
                                     IR::Signal.new(name: "#{path}#{port.name}", width: port.width)
                                   end
            end
          end
        end

        def instance(op)
          child, path = @children.fetch(op)
          if @local
            inputs = op.operands.each
            outputs = op.results.each
            connections = child.ports.map do |port|
              signal = if port.direction == :in
                         value(inputs.next)
                       else
                         @values.fetch(outputs.next.id).name
                       end
              IR::PortConnection.new(port_name: port.name, signal: signal, direction: port.direction, width: port.width)
            end
            @model.instances << IR::Instance.new(name: op.attributes.fetch('instanceName'),
                                                 module_name: child.name, connections: connections,
                                                 parameters: op.attributes.fetch('parameters', {}))
            return
          end
          self.class.new(@hierarchy, child.name, prefix: path, model: @model, probes: @probes).build
          child.ports.select { |p| p.direction == :in }.zip(op.operands).each do |port, id|
            drive("#{path}#{port.name}", value(id))
          end
        end

        def net(base, width)
          name = unique(base)
          @model.nets << IR::Net.new(name: name, width: width)
          IR::Signal.new(name: name, width: width)
        end

        def drive(name, expr)
          @model.assigns << IR::Assign.new(target: name, expr: expr)
        end

        def materialize(expr, base)
          return expr.name if expr.is_a?(IR::Signal)

          target = net(base, expr.width)
          drive(target.name, expr)
          target.name
        end

        def register(op)
          target = @values.fetch(op.results.first.id)
          ids = op.operands.dup
          data = value(ids.shift)
          clock = materialize(value(ids.shift), "#{target.name}_clock")
          data = mux(value(ids.shift), data, target) if op.name == 'seq.compreg.ce'
          unsupported(op, 'initial state operand') unless [0, 2].include?(ids.length)
          kind = op.attributes.key?('isAsync') ? :async : :sync
          reset = nil
          low = false
          reset_value = nil
          if ids.any?
            guard, literal = ids.map { |id| value(id) }
            if literal.is_a?(IR::Literal)
              reset_value = literal.value
              inverted = guard.inverted_bit_signal if guard.is_a?(IR::BinaryOp)
              low = !inverted.nil?
              reset = materialize(inverted || guard, "#{target.name}_reset")
            elsif kind == :async
              unsupported(op, 'asynchronous reset requires a constant value')
            end
            data = mux(guard, literal, data)
          end
          initial = op.attributes['preset']
          @model.regs << IR::Reg.new(name: target.name, width: target.width, reset_value: reset_value,
                                     initial_value: initial && integer(initial, target.width))
          stmt = IR::SeqAssign.new(target: target.name, expr: data)
          @model.processes << IR::Process.new(name: target.name, clock: clock, clocked: true,
                                              reset: reset, reset_kind: kind, reset_active_low: low,
                                              reset_values: reset ? { target.name => reset_value } : {},
                                              statements: [stmt])
        end

        def integer(attr, width = nil)
          token = attr.split.first
          n = case token
              when 'true' then 1
              when 'false' then 0
              else Integer(token, 0)
              end
          width ? n & ((1 << width) - 1) : n
        end

        def value(id)
          return @values[id] if @values.key?(id)

          op = @producers.fetch(id)
          if @active[id]
            path = @active.keys.drop_while { |key| key != id }
            # A mux can hold its previous data. FIRRTL and Verilog folding
            # also express a one-bit SR latch as (q | set) & !reset. With
            # stable controls, positive AND/OR feedback is monotone. A
            # selector or inversion on the cycle breaks that guarantee.
            hold = false
            scalar = path.all? { |key| @producers.fetch(key).results.first.width == 1 }
            gates = []
            path.each_with_index do |key, index|
              edge = @producers.fetch(key)
              case edge.name
              when 'comb.mux'
                unsupported(edge, 'combinational cycle through selector') if edge.operands.first == path[(index + 1) % path.size]
                hold = true
              when 'comb.and', 'comb.or'
                unsupported(edge, 'combinational cycle') unless scalar
                gates << edge.name
              when 'comb.concat', 'comb.extract', 'hw.wire' then next
              else unsupported(edge, 'combinational cycle')
              end
            end
            hold ||= gates.include?('comb.and') && gates.include?('comb.or')
            unsupported(op, 'combinational cycle') unless hold

            return @holds[id] ||= net("hold_#{id}", op.results.first.width)
          end

          @active[id] = true
          expr = expression(op)
          if (feedback = @holds.delete(id))
            drive(feedback.name, expr)
            expr = feedback
          elsif (hint = @hints[op]) && !@names.key?(hint)
            wire = net(hint, expr.width)
            drive(wire.name, expr)
            expr = wire
          end
          @values[id] = expr
          @active.delete(id)
          @values.fetch(id)
        end

        def mux(condition, yes, no)
          IR::Mux.new(condition: condition, when_true: yes, when_false: no, width: yes.width)
        end

        # Graph regions may route two disjoint ranges of one bus through
        # each other. Following all of a concat's inputs would create a
        # false cycle. Resolve only the operands touched by this slice.
        def extract(id, low, width)
          op = @producers[id]
          unless op&.name == 'comb.concat'
            return IR::Slice.new(base: value(id), range: low..(low + width - 1), width: width)
          end

          key = [id, low, width]
          if @slices.key?(key)
            return @slices[key] || unsupported(op, 'combinational cycle through slice')
          end

          @slices[key] = nil
          offset = op.results.first.width
          parts = op.operands.filter_map do |part|
            bits = @values[part]&.width || @producers.fetch(part).results.find { |result| result.id == part }.width
            offset -= bits
            left = [low - offset, 0].max
            right = [low + width - offset, bits].min
            next if left >= right

            left.zero? && right == bits ? value(part) : extract(part, left, right - left)
          end
          @slices[key] = parts.one? ? parts.first : IR::Concat.new(parts: parts, width: width)
        end

        def expression(op)
          unsupported(op, 'nested regions or multiple results') unless op.regions.zero? && op.results.size == 1

          result = op.results.first
          width = result.width
          attrs = op.attributes
          return array_expression(op) if result.depth.positive?
          return extract(op.operands.first, integer(attrs.fetch('lowBit')), width) if op.name == 'comb.extract'
          return firmem_read(op) if op.name == 'seq.firmem.read_port'

          args = op.operands.map { |id| value(id) }
          case op.name
          when 'hw.array_get' then read_word(*args)
          when 'hw.bitcast' then pack_array(args.first, width)
          when 'hw.constant'
            IR::Literal.new(value: integer(attrs.fetch('value'), width), width: width)
          when 'hw.wire'
            wire = net(attrs['name'] || "wire_#{result.id}", width)
            drive(wire.name, args.first)
            wire
          when 'seq.to_clock', 'seq.from_clock' then args.first
          when 'seq.clock_inv'
            inverted = IR::UnaryOp.new(op: :'~', operand: args.first, width: 1)
            name = materialize(inverted, "inverted_clock_#{result.id}")
            IR::Signal.new(name: name, width: 1)
          when 'comb.mux' then mux(*args)
          when 'comb.concat' then IR::Concat.new(parts: args, width: width)
          when 'comb.replicate'
            IR::Concat.new(parts: Array.new(width / args.first.width, args.first), width: width)
          when 'comb.parity' then IR::UnaryOp.new(op: :reduce_xor, operand: args.first, width: 1)
          when 'comb.icmp'
            pred = PREDICATES[integer(attrs.fetch('predicate'))]
            unsupported(op, 'unknown comparison predicate') unless pred
            IR::BinaryOp.new(op: pred, left: args.first, right: args.last, width: 1)
          when *BINARY.keys
            args.reduce { |a, b| IR::BinaryOp.new(op: BINARY.fetch(op.name), left: a, right: b, width: width) }
          else unsupported(op)
          end
        end
      end
    end
  end
end
