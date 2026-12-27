# frozen_string_literal: true

# Drive the same pin-level stimulus through the Ruby component and its
# generated MLIR or its CIRCT runtime projection. The caller also checks
# each result against hardware expectations to catch shared mistakes.
class GameboyComponentClock
  def self.run(component, clock: :clk_sys, reset: :reset, ruby: true, backend: :interpreter,
               program: component.to_mlir_hierarchy, **inputs)
    sim = RHDL::Sim::Native::IR::Simulator.new(program, backend: backend)
    model = component.new.cache_combinational_behavior!(static_expressions: true) if ruby
    driver = new(sim, model, clock)
    active = reset.to_s.end_with?('_n') ? 0 : 1
    driver.tick(reset => active, **inputs)
    driver.drive(reset => active ^ 1)
    yield driver
  ensure
    sim&.close
  end

  def initialize(sim, model, clock)
    @sim = sim
    @model = model
    @clock = clock
  end

  def drive(**inputs)
    inputs.each do |pin, value|
      raise ArgumentError, "Unknown input #{pin}" unless @sim.poke(pin.to_s, value)

      @model&.set_input(pin, value)
    end
    @sim.evaluate
    @model&.propagate
  end

  # Optional sampling runs on clock low with settled input pins.
  def tick(count = 1, **inputs)
    count.times do
      drive(**inputs, @clock => 0)
      yield if block_given?
      @sim.poke(@clock.to_s, 1)
      @sim.tick
      @model&.set_input(@clock, 1)
      @model&.propagate
    end
  end

  def [](pin)
    raise ArgumentError, "Unknown signal #{pin}" unless @sim.has_signal?(pin.to_s)

    value = @sim.peek(pin.to_s)
    if @model
      actual = @model.get_output(pin)
      raise "#{pin} differs between Ruby (#{actual.inspect}) and MLIR (#{value})" unless actual == value
    end
    value
  end
end
