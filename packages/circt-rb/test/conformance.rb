# frozen_string_literal: true

require 'circt/sim/rust'
require 'tmpdir'
require_relative 'counter_vectors'

CounterVectors.each do |bits, component, program, reference|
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
