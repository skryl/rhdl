# frozen_string_literal: true

# A frontend can emit ordinary HW/Comb/Seq MLIR without linking Ruby's DSL.
require 'circt/core'
require 'circt/test'

backend = ARGV.fetch(0, 'interpreter').to_sym
case backend
when :interpreter, :jit, :compiler then require 'circt/sim/rust'
when :arcilator then require 'circt/sim/arcilator'
when :verilator then require 'circt/sim/verilator'
else abort "Unsupported backend #{backend}"
end

compiler = CIRCT::Compiler.new
compiler.register(:inverter) do |bits, top:|
  raise ArgumentError, 'Invalid width' unless bits.is_a?(Integer) && bits.between?(1, 32)
  raise ArgumentError, 'Invalid top' unless top.to_s.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

  <<~MLIR
    hw.module @#{top}(in %a: i#{bits}, out y: i#{bits}) {
      %ones = hw.constant -1 : i#{bits}
      %out = comb.xor %a, %ones : i#{bits}
      hw.output %out : i#{bits}
    }
  MLIR
end

design = compiler.compile(4, top: 'Invert4', frontend: :inverter)
vectors = (0..15).map { |i| { inputs: { a: i }, outputs: { y: 15 - i } } }
CIRCT::Session.open(design, backend: backend) do |sim|
  CIRCT::Test.check(sim, vectors)
end
puts "#{design.top_name} passed #{vectors.size} vectors on #{backend}."
