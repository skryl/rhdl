# frozen_string_literal: true

require_relative '../sparc64/parity_helper'

module AO486UnitSupport
  # Compare the logic that reaches each output, register, memory and child
  # input. The generated MLIR may insert named probes or inline a shared
  # write-enable net. Trace its driver instead of counting temporary wires.
  class ModuleSignature < Sparc64ParityHelper::ModuleSignature
    IR = RHDL::Codegen::CIRCT::IR

    def signature(mod)
      @expressions.clear
      @drivers = {}
      @instance_outputs = {}
      instances = {}
      mod.instances.each do |inst|
        # Ruby identifiers encode the generated scope in gcache_0.ram.
        name = instance_name(inst)
        raise "Ambiguous instance #{name}" if instances.key?(name)

        instances[name] = true
        inst.connections.each do |conn|
          next unless conn.direction == :out

          @instance_outputs[conn.signal.to_s] = [name, conn.port_name.to_s]
        end
      end
      @active = {}
      mod.assigns.each do |assign|
        name = assign.target.to_s
        raise "Multiple drivers of #{mod.name}.#{name}" if @drivers.key?(name)

        @drivers[name] = assign.expr
      end

      outputs = mod.ports.select { |port| port.direction == :out }
      {
        parameters: stable_sort((mod.parameters || {}).map { |key, value| [key.to_s, value] }),
        ports: stable_sort(mod.ports.map { |p| [p.name.to_s, p.direction.to_s, p.width] }),
        regs: stable_sort(mod.regs.map { |r| [r.name.to_s, r.width, r.reset_value, r.initial_value] }),
        outputs: outputs.to_h { |p| [p.name.to_s, signal_signature(p.name, p.width)] },
        processes: stable_sort(mod.processes.map { |proc| process_signature(proc) }),
        instances: stable_sort(mod.instances.map { |inst| instance_signature(inst) }),
        memories: stable_sort(mod.memories.map { |m| [m.name.to_s, m.depth, m.width, m.initial_data] }),
        # Keep the original order. A later write can take priority on a collision.
        write_ports: mod.write_ports.map do |port|
          [port.memory.to_s, port.clock.to_s, expr_signature(port.addr), expr_signature(port.data), expr_signature(port.enable)]
        end,
        sync_read_ports: mod.sync_read_ports.map do |port|
          [port.memory.to_s, port.clock.to_s, expr_signature(port.addr), port.data.to_s, port.enable && expr_signature(port.enable)]
        end
      }
    end

    private

    def signal_signature(name, width)
      expr_signature(IR::Signal.new(name: name, width: width))
    end

    def process_signature(process)
      [process.clock, process.reset, process.reset_kind, process.reset_active_low, super]
    end

    def statement_signature(stmt)
      stmt.is_a?(IR::SeqAssign) ? [stmt.target.to_s, super] : super
    end

    def instance_name(inst)
      inst.name.to_s.tr('.', '_')
    end

    def instance_signature(inst)
      connections = inst.connections.map do |conn|
        source = expr_signature(conn.signal) if conn.direction == :in
        [conn.port_name.to_s, conn.direction.to_s, conn.width, source]
      end
      [instance_name(inst), inst.module_name.to_s, stable_sort((inst.parameters || {}).to_a), stable_sort(connections)]
    end

    def expr_signature(expr)
      if expr.is_a?(IR::Signal) && (driver = @drivers[expr.name.to_s])
        raise "Width mismatch at #{expr.name}" unless driver.width == expr.width
        raise "Combinational cycle at #{expr.name}" if @active[expr.name]

        @active[expr.name] = true
        result = expr_signature(driver)
        @active.delete(expr.name)
        return result
      end
      super
    end

    def expr_fields(expr)
      case expr
      when IR::Signal
        return [:signal, @instance_outputs.fetch(expr.name.to_s, expr.name.to_s), expr.width]
      when IR::UnaryOp
        if expr.op == :~ && expr.operand.width == expr.width
          ones = IR::Literal.new(value: (1 << expr.width) - 1, width: expr.width)
          expr = IR::BinaryOp.new(op: :^, left: expr.operand, right: ones, width: expr.width)
        end
      when IR::Slice
        expr = slice_parts(expr) if expr.base.is_a?(IR::Concat)
      end
      super(expand_comparison(expr))
    end

    # comb.extract can address a repeated word or its expanded concat.
    # Take just the overlapping bits, retaining most-significant-first order.
    def slice_parts(expr)
      offset = expr.base.width
      parts = expr.base.parts.filter_map do |part|
        offset -= part.width
        first = [0, expr.range.min - offset].max
        last = [part.width - 1, expr.range.max - offset].min
        next if first > last
        next part if first.zero? && last == part.width - 1

        IR::Slice.new(base: part, range: first..last, width: last - first + 1)
      end
      parts.one? ? parts.first : IR::Concat.new(parts: parts, width: expr.width)
    end

    # Raised DSL uses strict comparison OR equality for inclusive
    # comparisons because <= also assigns to an output proxy.
    def expand_comparison(expr)
      binary = RHDL::Codegen::CIRCT::IR::BinaryOp
      return expr unless expr.is_a?(binary) && %i[<= >=].include?(expr.op)

      strict = expr.op == :<= ? :< : :>
      comparison = binary.new(op: strict, left: expr.left, right: expr.right, width: 1)
      equality = binary.new(op: :==, left: expr.left, right: expr.right, width: 1)
      binary.new(op: :|, left: comparison, right: equality, width: expr.width)
    end
  end
end
