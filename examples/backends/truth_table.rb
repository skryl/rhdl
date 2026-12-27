# frozen_string_literal: true

# A backend for small combinational designs. Enumerate the input combinations
# once using the Rust interpreter. Replaying the resulting table needs only Ruby.
require 'rhdl/sim/session'

module TruthTable
  class Builder
    def build(design, target:, cache: nil)
      input_bits = design.interface.select { |p| p.direction == :in }.sum(&:width)
      outputs = design.interface.select { |p| p.direction == :out }
      if input_bits > 12 || outputs.size != 1 || !outputs.first.width.between?(1, 64)
        raise RHDL::Sim::Unsupported, 'The table accepts up to 12 input bits and one output of 1 to 64 bits'
      end
      if design.hierarchy.values.any? { |mod| mod.operations.any? { |op| op.name.start_with?('seq.', 'llhd.') } }
        raise RHDL::Sim::Unsupported, 'The table accepts combinational logic only'
      end

      reference = RHDL::Sim::Backends.default.build(design, backend: :interpreter, cache: cache)
      RHDL::Sim::Model.build(design, backend: :table, target: target, cache: cache,
                             tools: { table: 1, reference: reference.model_id }, file: 'values.bin') do |path|
        File.open(path, 'wb') do |file|
          RHDL::Sim::Session.open(reference) do |oracle|
            (1 << input_bits).times do |row|
              design.interface.each do |port|
                next unless port.direction == :in

                oracle.poke(port.name, row & ((1 << port.width) - 1))
                row >>= port.width
              end
              file.write([oracle.evaluate.peek(outputs.first.name)].pack('Q<'))
            end
          end
        end
      end
    end

    def open(model)
      Runtime.new(model.manifest.fetch('ports'), File.binread(model.path))
    end
  end

  class Runtime
    def initialize(ports, values)
      @values = values
      @inputs = {}
      @row = 0
      offset = 0
      ports.each do |port|
        name = port.fetch('name')
        if port.fetch('direction') == 'in'
          width = port.fetch('width')
          @inputs[name] = [offset, (1 << width) - 1]
          offset += width
        else
          @output = name
        end
      end
      raise ArgumentError, 'Invalid table size' unless @values.bytesize == 8 << offset

      evaluate
    end

    def has_signal?(name)
      @inputs.key?(name) || name == @output
    end

    def poke(name, value)
      return false unless @inputs.key?(name)

      offset, mask = @inputs.fetch(name)
      @row = (@row & ~(mask << offset)) | ((value & mask) << offset)
      true
    end

    def peek(name)
      return @result if name == @output

      offset, mask = @inputs.fetch(name)
      (@row >> offset) & mask
    end

    def evaluate
      @result = @values.unpack1('Q<', offset: 8 * @row)
    end
    alias tick evaluate

    def close
      @values = nil
    end
  end
end
