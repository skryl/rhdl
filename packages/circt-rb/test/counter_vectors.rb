# frozen_string_literal: true

require 'circt/dsl'
require 'circt/test'
require 'json'

# The model replay test and the workspace matrix drive the same Ruby
# reference and sample the same low and high clock phases.
module CounterVectors
  module_function

  def counter(bits)
    Class.new(CIRCT::SequentialComponent) do
      include CIRCT::DSL::Behavior
      include CIRCT::DSL::Sequential

      input :clock
      input :reset
      output :count, width: bits

      sequential clock: :clock, reset: :reset, reset_kind: :sync, reset_values: { count: 0 } do
        count <= count + lit(1, width: bits)
      end
    end
  end

  def vectors(counts)
    [0, *counts].each_with_index.flat_map do |count, index|
      reset = index.zero? ? 1 : 0
      before = index.zero? ? {} : { count: index == 1 ? 0 : counts[index - 2] }
      [
        { inputs: { reset: reset, clock: 0 }, outputs: before },
        { inputs: { reset: reset, clock: 1 }, commit: true, outputs: { count: count } }
      ]
    end
  end

  def each
    fixture = JSON.parse(File.read(File.expand_path('../../circt-conformance/counter.json', __dir__)))
    abort 'Unknown conformance format' unless fixture.fetch('format') == 'circt.conformance.counter.v1'
    fixture.fetch('cases').each do |test|
      bits = test.fetch('bits')
      component = counter(bits)
      program = vectors(test.fetch('counts'))
      reference = CIRCT::Test.check(component.new('counter'), program)
      yield bits, component, program, reference
    end
  end
end
