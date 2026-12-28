# frozen_string_literal: true

require 'circt/dsl'
require 'circt/test'
require 'circt/sim/rust'
require 'json'
require 'tmpdir'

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

fixture = JSON.parse(File.read(File.expand_path('../../circt-conformance/counter.json', __dir__)))
abort 'Unknown conformance format' unless fixture.fetch('format') == 'circt.conformance.counter.v1'
fixture.fetch('cases').each do |test|
  bits = test.fetch('bits')
  component = counter(bits)
  program = vectors(test.fetch('counts'))
  reference = CIRCT::Test.check(component.new('counter'), program)
  design = CIRCT.compile(component, frontend: :ruby, top: 'Counter')
  raise 'Unexpected top' unless design.top_name == 'Counter'

  Dir.mktmpdir do |cache|
    model = CIRCT::Backends.default.build(design, backend: :interpreter, cache: cache, debug: true)
    # Once a model is built the host tools must no longer be needed.
    path = ENV['PATH']
    begin
      ENV['PATH'] = ''
      CIRCT::Session.open(CIRCT::Model.load(File.dirname(model.path))) do |sim|
        raise 'Reference mismatch' unless CIRCT::Test.check(sim, program) == reference
      end
    ensure
      ENV['PATH'] = path
    end
  end
  puts "Verified #{bits}-bit counter on Ruby and the reloaded Rust model"
end
