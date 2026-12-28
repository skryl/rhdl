# frozen_string_literal: true

require 'rhdl'

class ConformanceAccumulator < RHDL::Sim::SequentialComponent
  include RHDL::DSL::Behavior
  include RHDL::DSL::Sequential
  input :clk
  input :rst
  input :en
  input :d, width: 8
  output :q, width: 8

  sequential clock: :clk, reset: :rst, reset_kind: :async, reset_values: { q: 0 } do
    q <= mux(en, q + d, q)
  end
end

# The same pin transitions run under --disable-gems and on compiled models.
# Check an independent oracle as well as agreement between implementations.
module AccumulatorVectors
  SEED = 20_261_227

  def self.ruby_trace
    require 'open3'
    require 'rbconfig'

    env = { 'PATH' => '/nonexistent', 'RHDL_MINIMAL_RUNTIME' => '1', 'RUBYOPT' => nil, 'RUBYLIB' => nil }
    lib = File.expand_path('../../../lib', __dir__)
    output, status = Open3.capture2e(env, RbConfig.ruby, '--disable-gems', "-I#{lib}", __FILE__)
    raise "Ruby reference failed (#{status})\n#{output}" unless status.success?

    output.strip.split(',').map { |x| Integer(x) }
  end

  def self.check(backend)
    random = Random.new(SEED)
    vectors = [[1, 1, 127], [0, 1, 250], [0, 1, 10], [0, 0, 50]]
    vectors += Array.new(252) { [random.rand(24).zero? ? 1 : 0, random.rand(2), random.rand(256)] }
    q = 0
    trace = []
    vectors.each_with_index do |(rst, en, data), cycle|
      events = [[0, rst], [1, rst]]
      events.unshift([0, 0], [0, 1]) if cycle == 4
      events.each do |clk, reset|
        pins = { d: data, en: en, rst: reset, clk: clk }
        q = 0 if reset == 1
        q = (q + data) % 256 if clk == 1 && reset == 0 && en == 1
        observed = yield pins
        unless observed == q
          raise "#{backend} seed=#{SEED} cycle=#{cycle} #{pins.inspect} expected q=#{q} got #{observed}"
        end
        trace << observed
      end
    end
    trace
  end
end

if $PROGRAM_NAME == __FILE__
  check_runtime = lambda do
    abort 'compiler loaded' if defined?(RHDL::Codegen::CIRCT::Host)
    unexpected = $LOADED_FEATURES.grep(%r{(?:\A|/)rhdl/(?:sim/native/|sim/session\.rb|codegen/circt/(?:host|verifier)\.rb)})
    abort "Unexpected runtime dependencies #{unexpected.join(', ')}" unless unexpected.empty?
  end
  check_runtime.call
  dut = ConformanceAccumulator.new('dut')
  trace = AccumulatorVectors.check(:ruby) do |pins|
    pins.each { |name, value| dut.set_input(name, value) }
    dut.propagate
    dut.get_output(:q)
  end
  check_runtime.call
  puts trace.join(',')
end
