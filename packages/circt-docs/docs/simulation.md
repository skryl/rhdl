# HDL Simulation Engine

RHDL provides multiple simulation backends at different abstraction levels, from high-level Ruby behavioral simulation to low-level native Rust gate simulation. This document covers all simulation modes and their performance characteristics.

## Table of Contents

1. [Overview](#overview)
2. [Ruby Behavioral Simulation](#ruby-behavioral-simulation)
3. [Gate-Level Simulation](#gate-level-simulation)
4. [Native Rust Extensions](#native-rust-extensions)
5. [IR-Level Simulation](#ir-level-simulation)
6. [Performance Comparison](#performance-comparison)
7. [Benchmarking](#benchmarking)

---

## Overview

Use `require 'rhdl'` before the Ruby examples. Install the
[pinned CIRCT tools](circt.md#install-the-compiler) before compiling
a design for a native backend, netlist or RTL export.

| Execution path | Input | Required at run time |
|---|---|---|
| Ruby reference | An instantiated Ruby component | Ruby and RHDL's Ruby source |
| Native IR | Saved model directory with a `.rhdp` plan | Selected IR extension |
| Native netlist | Gate netlist | Selected netlist extension |
| Verilator | Exported Verilog | Compiled Verilator model |
| Arcilator | CIRCT MLIR | Compiled Arcilator model |

A native engine can load a compatible saved payload without CIRCT.
Passing MLIR text to the IR simulator invokes CIRCT verification.
The [Apple II runner](apple2.md#simulation-backends) demonstrates all
five modes.

---

## Ruby Behavioral Simulation

The Ruby behavioral simulation is the primary development mode, executing component logic directly in Ruby.

### Core Classes

#### SignalValue

Represents a signal value with multi-bit support and special states:

```ruby
# Create signal values
val = RHDL::Sim::SignalValue.new(0x42, width: 8)
val.to_i      # => 66
val.to_s      # => "01000010"
val[0]        # => 0 (LSB)
val[6]        # => 1
val.zero?     # => false

# Special values
unknown = RHDL::Sim::SignalValue::X  # Unknown/uninitialized
high_z = RHDL::Sim::SignalValue::Z   # High impedance (tri-state)
```

#### Wire

Wires carry signals between components with change notifications:

```ruby
wire = RHDL::Sim::Wire.new("data_bus", width: 8)

# Set and get values
wire.set(0x42)
wire.get       # => 66
wire.bit(0)    # => 0

# Change notifications for event-driven simulation
wire.on_change { |new_val| puts "Changed to #{new_val.to_i}" }
wire.set(0x43)  # Prints: "Changed to 67"

```

#### Clock

Special wire for clock signals with edge detection:

```ruby
clk = RHDL::Sim::Clock.new("sys_clk", period: 10)

clk.tick           # Toggle clock
clk.rising_edge?   # Check for 0->1 transition
clk.falling_edge?  # Check for 1->0 transition
clk.cycle_count    # Number of complete cycles
```

### Component Base Class

All components inherit from `RHDL::Sim::Component`:

```ruby
class MyComponent < RHDL::Sim::Component
  input :a, width: 8
  input :b, width: 8
  output :result, width: 8
  wire :temp, width: 16  # Internal signal

  behavior do
    temp <= a + b
    result <= temp[7..0]
  end
end
```

#### Port Access Methods

| Method | Description |
|--------|-------------|
| `input(name, width: 1)` | Define an input port |
| `output(name, width: 1)` | Define an output port |
| `wire(name, width: 1)` | Define an internal signal |
| `in_val(name)` | Get input value as integer |
| `out_set(name, value)` | Set output value |
| `set_input(name, value)` | Set input from external source |
| `get_output(name)` | Get output value |

### Sequential Components

For clocked components, use `SequentialComponent`:

```ruby
class MyRegister < RHDL::Sim::SequentialComponent
  include RHDL::DSL::Sequential

  input :d, width: 8
  input :clk
  input :rst
  input :en
  output :q, width: 8

  sequential clock: :clk, reset: :rst, reset_values: { q: 0 } do
    q <= mux(en, d, q)
  end
end
```

### Two-Phase Sequential Semantics

At a clock edge, registers sample the inputs and memory data from before
the update. A sibling or parent register sees the previous value of a
child register on that edge. After sampling, the simulator commits the
updates and settles the combinational logic. Independently clocked
memory ports respond to their own edges.

### Simulator Class

Connect a clock to a register and run a cycle. `sim.step` propagates
combinational changes without toggling the clock.

```ruby
sim = RHDL::Sim::Simulator.new
clk = sim.add_clock(RHDL::Sim::Clock.new('clk'))
reg = sim.add_component(RHDL::HDL::Register.new('reg', width: 8))
RHDL::Sim::Component.connect(clk, reg.inputs.fetch(:clk))
reg.set_input(:d, 42)
reg.set_input(:en, 1)
reg.set_input(:rst, 0)
sim.run(1)
p reg.get_output(:q)  # => 42
```

### Propagation Strategies

When you drive an instance hierarchy in Ruby, propagate both the low and
high clock levels. At a rising edge the root and nested registers sample
their inputs before any of them publish new outputs. Synchronous reads
see the pre-write contents of RAM on that edge. Each port follows its own
clock. The [hierarchy tests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/hdl/sequential_hierarchy_spec.rb)
compare the Ruby waveform to the native interpreter and compiler.

**Event-Driven Propagation** (default after `initialize_graph`):
- Only evaluates components marked dirty
- Marks dependent components dirty when outputs change
- Max 1000 iterations with convergence warning

**Polling Propagation** (fallback):
- Evaluates all components every iteration
- Detects output changes and repeats if needed

The polling loop, in outline, compares outputs after each pass.

```ruby
def propagate_all
  max_iterations = 1000
  iterations = 0
  begin
    changed = false
    @components.each do |c|
      old_outputs = c.outputs.transform_values(&:get)
      c.propagate
      new_outputs = c.outputs.transform_values(&:get)
      changed ||= old_outputs != new_outputs
    end
    iterations += 1
  end while changed && iterations < max_iterations
end
```

### Behavior Block Execution

Behavior blocks execute in a `BehaviorContext` that provides:

```ruby
behavior do
  # Operators
  result <= a & b      # Bitwise AND
  result <= a | b      # Bitwise OR
  result <= a ^ b      # Bitwise XOR
  result <= ~a         # Bitwise NOT
  result <= a + b      # Addition
  result <= a - b      # Subtraction

  # Conditional
  result <= mux(sel, when_true, when_false)

  # Case selection
  result <= case_select(op, {
    0 => a + b,
    1 => a - b,
    2 => a & b
  }, default: 0)

  # Literals with explicit width
  result <= lit(0xFF, width: 8)

  # Local variables (intermediate wires)
  sum = local(:sum, a + b, width: 9)
  result <= sum[7..0]
  cout <= sum[8]

  # Bit selection and slicing
  result <= a[7]       # Single bit
  result <= a[7..4]    # Slice

  # Concatenation
  result <= high.concat(low)

  # Replication
  sign_ext <= sign_bit.replicate(8)
end
```

---

## Gate-Level Simulation

Gate-level simulation evaluates circuits at the primitive gate level using the netlist IR.

### Gate-Level IR

A netlist contains one-bit nets, combinational gates, clocked storage and
a dependency schedule. Its input and output names include a component or
module prefix.

### Lowering HDL to Gates

```ruby
require 'rhdl'

design = RHDL::HDL::FullAdder.to_circt_design(top_name: 'fa')
ir = RHDL::Codegen::Netlist::Lower.from_components(design, name: 'fa')
File.write('fa.netlist.json', ir.to_json)
```

The [netlist guide](gate_level_backend.md#native-netlist-runtime-simulatorrb)
shows how to load the saved file.

### SIMD Lanes Architecture

Gate-level simulators use a "lanes" architecture for parallel simulation:

```
Lane 0:  Test vector 0 (bit 0 of each u64)
Lane 1:  Test vector 1 (bit 1 of each u64)
...
Lane 63: Test vector 63 (bit 63 of each u64)

Net value = u64 where bit[i] = output for test vector i
```

For a one-bit port, `poke` accepts an integer whose bits select lanes.
For a bus, pass an array of integers with one value per lane. For example,
`[10, 5]` drives lane 0 with 10 and lane 1 with 5. A bus read with `peek`
returns lane masks, starting with bit zero of the bus. With up to 64 lanes
there is one mask per bit. The [ALU example](#example-complete-simulation-workflow)
shows how to read a word from a single lane.

### Ruby Gate Simulator

To inspect the netlist produced above in Ruby, select the reference
implementation explicitly. The native wrappers never switch to Ruby when
an extension is missing.

```ruby
require 'rhdl/sim/native/netlist/simulator'

sim = RHDL::Sim::Native::Netlist::RubySimulator.new(ir, lanes: 4)
sim.poke('fa.a', 0b1010)
sim.poke('fa.b', 0b1100)
sim.poke('fa.cin', 0)
sim.evaluate
p [sim.peek('fa.sum'), sim.peek('fa.cout')]  # => [6, 8]
```

### Gate Evaluation

The simulator evaluates the scheduled gates in dependency order. A clock
edge updates storage from the sampled inputs. Combinational evaluation
then reflects the updated values.

---

## Native Rust Extensions

The [Rust runtime](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-runtime/README.md)
provides the IR and netlist engines. The paths and build command below
use the [integrated workspace](circt.md#set-up-the-workspace).

### Available Extensions

| Extension | Path | Binding | Purpose |
|-----------|------|---------|---------|
| ISA Simulator | `examples/mos6502/utilities/simulators/isa_simulator_native/` | Fiddle | 6502 CPU emulation |
| Netlist Interpreter | `lib/rhdl/sim/native/netlist/netlist_interpreter/` | Fiddle | Gate interpretation |
| Netlist JIT | `lib/rhdl/sim/native/netlist/netlist_jit/` | Cranelift + Fiddle | Gate JIT compilation |
| Netlist Compiler | `lib/rhdl/sim/native/netlist/netlist_compiler/` | rustc + Fiddle | Gate AOT compilation |
| IR Interpreter | `lib/rhdl/sim/native/ir/ir_interpreter/` | Fiddle | Bytecode interpreter |
| IR JIT | `lib/rhdl/sim/native/ir/ir_jit/` | Cranelift + Fiddle | Bytecode JIT |
| IR Compiler | `lib/rhdl/sim/native/ir/ir_compiler/` | rustc + Fiddle | Bytecode AOT |

### Building Extensions

```bash
bundle exec rake native:build native:check
```

### Unified Netlist Simulator

Choose `:interpreter`, `:jit` or `:compiler` for a specific native engine.
Supply a verified design to `RHDL::Sim.gate_level`, or an existing netlist
to the native constructor.

```ruby
require 'rhdl'
require 'rhdl/codegen/netlist/ir'
require 'rhdl/sim/native/netlist/simulator'

ir = RHDL::Codegen::Netlist::IR.from_json(File.read('fa.netlist.json'))
sim = RHDL::Sim::Native::Netlist::Simulator.new(ir, backend: :interpreter, lanes: 1)
begin
  sim.poke('fa.a', 1)
  sim.poke('fa.b', 1)
  sim.poke('fa.cin', 0)
  sim.evaluate
  p [sim.peek('fa.sum'), sim.peek('fa.cout')]  # => [0, 1]
ensure
  sim.close
end
```

---

## IR-Level Simulation

The native IR backends operate on words. A bus value is an integer,
whereas the netlist simulator represents each bit by a lane mask.

### Building a model

Compile the adder for one backend. Use the same design for additional
backends by changing the `backend:` argument at build time.

```ruby
require 'rhdl'
require 'rhdl/sim/session'

design = RHDL::HDL::FullAdder.to_circt_design(top_name: 'fa')
model = RHDL::Sim::Backends.default.build(design, backend: :interpreter, cache: 'build')
File.write('fa.path', File.dirname(model.path))
```

### Running a saved design

The model directory contains a manifest, the execution plan and optional
debug information. The following code uses the native extension recorded
in the manifest. It works without CIRCT.

```ruby
require 'rhdl/sim/session'

model = RHDL::Sim::Model.load(File.read('fa.path'))
RHDL::Sim::Session.open(model) do |sim|
  sim.poke('a', 1).poke('b', 1).poke('cin', 0).evaluate
  sim.expect('sum', 0).expect('cout', 1)
end
```

See [compile once and run](circt.md#compile-once-and-run) for backend
selection, edge timing, diagnostics and compatibility with saved JSON.

### ISA Simulator (Native MOS6502)

The example also provides an instruction-set simulator. Run two
instructions that load and increment X.

```ruby
require 'rhdl'
require_relative 'examples/mos6502/utilities/simulators/isa_simulator_native'

cpu = RHDL::Examples::MOS6502::ISASimulatorNative.new
begin
  cpu.load_bytes([0xa2, 0x41, 0xe8], 0x8000)
  cpu.poke(0xfffc, 0x00)
  cpu.poke(0xfffd, 0x80)
  cpu.reset
  2.times { cpu.step }
  p cpu.x  # => 66
ensure
  cpu.close
end
```

---

## Performance Comparison

### Gate-Level Simulators

**16-bit ALU, 10,000 iterations:**

| Backend | Time | Rate | Speedup |
|---------|------|------|---------|
| Ruby SimCPU | 0.457s | 21,898 iter/s | 1.0x |
| Rust Interpreter | 0.023s | 427,350 iter/s | 19.5x |

**Sequential Logic (8 DFFs), 10,000 iterations:**

| Backend | Time | Rate | Speedup |
|---------|------|------|---------|
| Ruby SimCPU | 0.342s | 29,238 iter/s | 1.0x |
| Rust Interpreter | 0.016s | 641,025 iter/s | 21.9x |

### IR-Level Simulators

**MOS6502 CPU, 5M cycles (Karateka game):**

| Backend | Time | Rate | Speedup vs JIT |
|---------|------|------|----------------|
| Interpreter | Skip | ~60K/s | - |
| JIT | 8.23s | 607K/s | 1.0x |
| Compiler | 2.15s | 2.33M/s | 3.8x |
| Verilator | 0.88s | 5.71M/s | 9.4x |

**Apple II Full System, 5M cycles:**

| Backend | Time | Rate | Speedup vs JIT |
|---------|------|------|----------------|
| JIT | 15.23s | 328K/s | 1.0x |
| Compiler | 4.57s | 1.09M/s | 3.3x |
| Verilator | 1.23s | 4.05M/s | 12.3x |

### ISA Simulator

**Simple loop (255 count-down):**

| Backend | Time | Speedup |
|---------|------|---------|
| Ruby ISA | 12.5ms | 1.0x |
| Native (internal) | 0.8ms | 15.6x |
| Native (I/O handler) | 0.9ms | 13.9x |

---

## Benchmarking

### Running Benchmarks

```bash
# Gate-level simulation benchmark
bundle exec rake bench:native[gates]
RHDL_BENCH_LANES=128 RHDL_BENCH_CYCLES=1000000 bundle exec rake bench:native[gates]

# 8-bit CPU FastHarness benchmark
bundle exec rake bench:native[cpu8bit]
bundle exec rake bench:native[cpu8bit,5000000]  # 5M cycles

# MOS6502 CPU benchmark
bundle exec rake bench:native[mos6502]
bundle exec rake bench:native[mos6502,5000000]  # 5M cycles

# Apple II full system benchmark
bundle exec rake bench:native[apple2]
bundle exec rake bench:native[apple2,2000000]  # 2M cycles

# Test suite benchmarks
bundle exec rake spec:bench            # 20 slowest tests
bundle exec rake spec:bench[all,50]    # 50 slowest tests
bundle exec rake spec:bench[hdl,20]    # HDL tests
bundle exec rake spec:bench[mos6502,20] # MOS6502 tests

# Detailed timing analysis
bundle exec rake spec:bench:timing      # Per-file timing
bundle exec rake spec:bench:quick       # Category summary
```

### Programmatic Benchmarking

```ruby
require 'benchmark'
require 'rhdl'
require 'rhdl/sim/native/netlist/simulator'

alu = RHDL::HDL::ALU.new('alu', width: 8)
ir = RHDL::Codegen::Netlist::Lower.from_components([alu])
ruby_sim = RHDL::Sim::Native::Netlist::RubySimulator.new(ir, lanes: 64)
native_sim = RHDL::Sim::Native::Netlist::Simulator.new(ir, backend: :interpreter, lanes: 64)
begin
  ruby_time = Benchmark.realtime { 10_000.times { ruby_sim.evaluate } }
  native_time = Benchmark.realtime { 10_000.times { native_sim.evaluate } }
  puts "Ruby took #{ruby_time}s and native took #{native_time}s"
ensure
  native_sim.close
end
```

### Benchmark Output Example

```
MOS6502 CPU IR Benchmark - Karateka Game Code
Cycles per run: 5000000
ROM: examples/mos6502/software/roms/appleiigo.rom

Generating MOS6502::CPU IR... done (0.234s)

Interpreter: SKIPPED (cycles > 100K, too slow)

JIT: initializing... loading... running 5000000 cycles... done
  Init time: 0.123s
  Run time:  8.234s
  Rate:      607,520 cycles/s (0.61M/s)
  Final PC:  0xB8F2

Compiler: initializing... loading... running 5000000 cycles... done
  Init time: 0.145s
  Run time:  2.145s
  Rate:      2,329,693 cycles/s (2.33M/s)
  Final PC:  0xB8F2

Summary
======================================
Runner           Status  Init       Run        Rate
================================================
JIT              OK      0.123s     8.234s     0.61M/s
Compiler         OK      0.145s     2.145s     2.33M/s

Performance Ratios:
  Compiler vs JIT: 3.8x
```

---

## Debugging Support

### Debug Simulator

Enhanced simulator with breakpoints and waveform capture:

```ruby
require 'rhdl'
require 'rhdl/debug'

sim = RHDL::Debug::DebugSimulator.new
counter = RHDL::HDL::Counter.new('cnt', width: 8)
clk = RHDL::Sim::Clock.new('clk')
sim.add_component(counter)
sim.add_clock(clk)
RHDL::Sim::Component.connect(clk, counter.inputs[:clk])
counter.set_input(:rst, 0)
counter.set_input(:en, 1)
counter.set_input(:load, 0)
counter.set_input(:up, 1)

# Signal probing
sim.probe(counter, :q)
sim.probe(clk, nil)

# Breakpoints
bp = sim.add_breakpoint { |s| s.current_cycle == 100 }
sim.on_break = ->(s, bp) {
  puts "Breakpoint hit at cycle #{s.current_cycle}"
  puts s.dump_state
}

# Watchpoints
wp = sim.watch(counter.outputs[:q], type: :equals, value: 10) do |s|
  puts "Counter reached 10!"
end

# Run with debugging
sim.run(200)

# Export waveform
File.write("waveform.vcd", sim.waveform.to_vcd)
```

### Watchpoint Types

| Type | Description |
|------|-------------|
| `:change` | Signal changes from previous value |
| `:equals` | Signal equals specified value |
| `:not_equals` | Signal not equal to value |
| `:greater` | Signal greater than value |
| `:less` | Signal less than value |
| `:rising_edge` | 0→1 transition |
| `:falling_edge` | 1→0 transition |

### Step-by-Step Execution

```ruby
sim.enable_step_mode
sim.step_cycle       # One complete clock cycle
sim.step_half_cycle  # One clock edge
sim.pause
sim.resume
```

---

## Best Practices

### Choosing a Backend

1. **Development/Debugging**: Use Ruby behavioral simulation
2. **Functional Testing**: Use the Ruby reference or native interpreter
3. **Regression Testing**: Use Rust JIT for faster turnaround
4. **Long Simulations**: Use Rust Compiler with SIMD
5. **Reference Validation**: Use Verilator or CIRCT/MLIR (Arcilator) for golden comparison

### Performance Optimization

1. **Minimize propagation calls**: Group input changes before propagating
2. **Use hierarchical design**: Encapsulate complex logic in subcomponents
3. **Avoid deep combinational chains**: They require more iterations to converge
4. **Cache frequently accessed values**: Store intermediate results in internal signals
5. **Use native extensions**: 10-20x speedup for gate-level, 3-10x for IR-level
6. **Batch operations**: Use `run_ticks(n)` instead of `n.times { tick }`

### Memory Considerations

| Simulation Mode | Memory per Net | Typical Usage |
|-----------------|----------------|---------------|
| Behavioral | ~200 bytes | Small designs |
| Gate-level (Ruby) | 8 bytes (u64) | Medium designs |
| Gate-level (Rust) | 8 bytes (u64) | Large designs |
| IR-level | Variable | CPU simulation |

---

## Example: Complete Simulation Workflow

A single simulation lane can check an eight-bit addition against Ruby.
Write one value per lane, then reconstruct the result from its output masks.

```ruby
require 'rhdl'

alu = RHDL::HDL::ALU.new('alu', width: 8)
sim = RHDL::Sim.gate_level([alu], backend: :interpreter, lanes: 1)
begin
  { a: 10, b: 5, op: RHDL::HDL::ALU::OP_ADD, cin: 0 }.each do |port, value|
    alu.set_input(port, value)
    sim.poke("alu.#{port}", [value])
  end
  alu.propagate
  sim.evaluate
  result = sim.peek('alu.result').each_with_index.sum { |bit, i| bit << i }
  raise 'ALU mismatch' unless result == alu.get_output(:result)
  p result  # => 15
ensure
  sim.close
end
```
