# Gate-Level Synthesis Backend

Lower a [verified CIRCT design](circt.md) to logic gates and state elements
for structural inspection or parallel functional tests. Install the pinned
tools to compile a new design. A saved gate netlist can be loaded with its
runtime alone.

## Overview

The [synthesis adapter](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rb/gems/circt-synth/lib/rhdl/codegen/netlist/synthesis.rb) takes
the selected hierarchy and runs CIRCT Synth on a private copy. The gate
backend maps the result to nets and state cells, then schedules the logic
for lane simulation. The same design can be exported with firtool or run
on any compatible word-level backend without synthesizing gates.

## Architecture

```text
All frontends → verified CIRCT design ──────────→ firtool → Verilog
                       │
                       └── CIRCT Synth
                                │
                         gate wiring and state cells
                                │
                         netlist and schedule
                             ├── JSON
                             └── native interpreter, JIT or compiler
```

## Primitive Gates

The backend uses seven combinational primitives plus flip-flops:

| Gate | Inputs | Function | Notes |
|------|--------|----------|-------|
| `AND` | 2+ | `a & b` | N-ary AND reduced to binary tree |
| `OR` | 2+ | `a \| b` | N-ary OR reduced to binary tree |
| `XOR` | 2 | `a ^ b` | Binary only |
| `NOT` | 1 | `~a` | Inverter |
| `MUX` | 3 | `sel ? t : f` | 2-to-1 multiplexer (select, when_true, when_false) |
| `BUF` | 1 | `a` | Buffer/identity (used for fan-out) |
| `CONST` | 0 | `value` | Constant 0 or 1 |

**Sequential Element:**

| Element | Inputs | Function |
|---------|--------|----------|
| `DFF` | d, clk, rst, en | D flip-flop with optional reset and enable |

## Netlist IR Structure

`RHDL::Codegen::Netlist::IR` stores numbered nets, port maps, primitive
operations, state elements and the gate evaluation schedule. Port names
include the top instance or module name. Each bus maps to a list of net
indices starting at bit zero.

### Gate Structure

A gate records its type, input net indices and output net. A constant
also stores its value. The serialization uses lowercase types such as
`and`, `xor` and `mux`.

### DFF Structure

A flip-flop records its D and Q nets, clock, optional enable and reset
signals, and reset and initial values. A writable memory word can have
additional clocked write ports. The serialized `clock_inputs` array identifies
clock input nets. SR latches have a separate `sr_latches` array.

## Supported Components

The `rhdl gates --export` batch includes these 53 components. Custom
components can also use the Ruby entry point when their operations and
state can be expressed by the gate backend.

### Gates (13 components)
- `AndGate`, `OrGate`, `XorGate`, `NotGate`
- `NandGate`, `NorGate`, `XnorGate`
- `Buffer`, `TristateBuffer`
- `BitwiseAnd`, `BitwiseOr`, `BitwiseXor`, `BitwiseNot`

### Sequential (12 components)
- `DFlipFlop`, `DFlipFlopAsync`
- `TFlipFlop`, `JKFlipFlop`
- `SRFlipFlop`, `SRLatch`
- `Register`, `RegisterLoad`, `ShiftRegister`
- `Counter`, `ProgramCounter`, `StackPointer`

### Arithmetic (10 components)
- `HalfAdder`, `FullAdder`, `RippleCarryAdder`
- `Subtractor`, `AddSub`, `IncDec`
- `Comparator`
- `Multiplier` (array multiplier)
- `Divider` (restoring divider)
- `ALU` (16 operations)

### Combinational (16 components)
- `Mux2`, `Mux4`, `Mux8`
- `Demux2`, `Demux4`
- `Decoder2to4`, `Decoder3to8`
- `Encoder4to2`, `Encoder8to3`
- `BarrelShifter`
- `BitReverse`, `SignExtend`, `ZeroExtend`
- `ZeroDetect`, `PopCount`, `LZCount`

### CPU (2 components)
- `InstructionDecoder`
- `RHDL::HDL::CPU::CPU` (8-bit CPU)

## Usage

### Basic Synthesis

```ruby
require 'rhdl'

design = RHDL::HDL::FullAdder.to_circt_design(top_name: 'fa')
ir = RHDL::Codegen::Netlist::Lower.from_components(design, name: 'fa')
p ir.inputs.keys   # includes "fa.a", "fa.b" and "fa.cin"
p ir.outputs.keys  # includes "fa.sum" and "fa.cout"
p [ir.gates.length, ir.dffs.length, ir.net_count]
```

To preserve existing Ruby wire connections between several instances,
pass an array of those instances to `from_components`.

### Export to JSON

Save the netlist produced above. This JSON records gate connectivity
and state for the lane simulators. The [word-level backends](circt.md#compile-once-and-run)
use separate model directories.

```ruby
File.write('fa.netlist.json', ir.to_json)
```

### CLI Export

```bash
# Export all supported components to JSON netlists
rhdl gates --export

# Export specific CPU components
rhdl gates --simcpu

# Show synthesis statistics
rhdl gates --stats

# Clean generated files
rhdl gates --clean
```

### Rake Tasks

```bash
# Build/check native backends used by gate-level simulation
bundle exec rake native:build native:check

# Run gate-level benchmark
bundle exec rake bench:native[gates,5000000]
```

## Synthesis and state

The pinned compiler accepts `--convert-comb-to-synth`. For arithmetic and
comparisons the adapter also uses `--synth-lower-word-to-bits`,
`--synth-lower-variadic` and `--synth-structural-hash`. The resulting
AND-inverter graph can share logic between outputs. The exact network
depends on the CIRCT release and may change on a toolchain upgrade.

A primitive-only circuit can keep native XOR, OR and multiplexer cells.
Array updates and transparent latch feedback require state-aware handling.
The adapter leaves their muxes intact and avoids passes that require an
acyclic integer graph. The lane runtime handles resets, enables, storage,
memory initialization and port timing. Unsupported residual operations
produce a diagnostic during compilation.

For a new gate component, compare the ports and lane outputs with its
Ruby behavior. [State parity](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/sim/native/netlist/state_parity_spec.rb)
covers memory ordering and reset behavior. The Apple II diagnostic also
exercises a complete processor in the gate simulator.

## Simulation Backends

### Native Netlist Runtime (`simulator.rb`)

Load `fa.netlist.json` with the native interpreter. This does not
invoke CIRCT. Use `:jit` or `:compiler` to select a different installed engine.

```ruby
require 'rhdl'
require 'rhdl/codegen/netlist/ir'
require 'rhdl/sim/native/netlist/simulator'

ir = RHDL::Codegen::Netlist::IR.from_json(File.read('fa.netlist.json'))
sim = RHDL::Sim::Native::Netlist::Simulator.new(ir, backend: :interpreter, lanes: 4)
begin
  sim.poke('fa.a', 0b1010)
  sim.poke('fa.b', 0b1100)
  sim.poke('fa.cin', 0)
  sim.evaluate
  p [sim.peek('fa.sum'), sim.peek('fa.cout')]  # => [6, 8]
ensure
  sim.close
end
```

Here a scalar input mask contains one bit per test vector. The four
lanes evaluate `0+0`, `1+0`, `0+1` and `1+1`. To drive a bus, pass
`poke` an array of integer values, one per lane. On a bus with up to
64 lanes, `peek` returns a mask for each bit, least significant bit first.
See the [single-lane ALU example](simulation.md#example-complete-simulation-workflow).
Use `evaluate` for combinational logic and `tick` for sequential execution.

## Topological Sort

Gates must be evaluated in dependency order. The `toposort.rb` module implements Kahn's algorithm:

```ruby
schedule = RHDL::Codegen::Netlist::Toposort.schedule(ir.gates)
# Returns array of gate indices in evaluation order
```

**Algorithm:**
1. Build dependency graph from gate inputs/outputs
2. Find gates with no dependencies (inputs come from component inputs)
3. Add to schedule, remove from graph
4. Repeat until all gates scheduled
5. Detect cycles (indicates combinational loop error)

## Gate Counts

Use `bundle exec rhdl gates --stats` for the current component list,
gate counts, flip-flop counts and net counts. The counts depend on
the width and logic of the selected component.

## Verification Flow

Compare all eight full-adder input combinations against the Ruby reference.
The test below uses a single lane so the same scalar inputs can drive both.

```ruby
require 'rhdl'

adder = RHDL::HDL::FullAdder.new('fa')
sim = RHDL::Sim.gate_level([adder], backend: :interpreter, lanes: 1)
begin
  8.times do |n|
    %i[a b cin].each_with_index do |port, bit|
      adder.set_input(port, n[bit])
      sim.poke("fa.#{port}", n[bit])
    end
    adder.propagate
    sim.evaluate
    %i[sum cout].each do |port|
      raise "Mismatch at #{n} on #{port}" unless sim.peek("fa.#{port}") == adder.get_output(port)
    end
  end
ensure
  sim.close
end
```

### Icarus Verilog

Install Icarus Verilog for the separate Verilog checks. Run the focused
netlist and export specs from the [workspace root](circt.md#set-up-the-workspace).

```bash
bundle exec rspec spec/rhdl/codegen/netlist_design_spec.rb \
  spec/rhdl/codegen/gate_level_equivalence_spec.rb \
  spec/rhdl/codegen/export_verilog_spec.rb
```

## Limitations

- Gate simulation models functional behavior without propagation delays.
- Writable memory expands to clocked storage and address logic. Large
  arrays can use substantially more memory than the word-level simulator.
- Clocks, memory ports and resets come from the verified design. State
  updated only by external Ruby code cannot be synthesized as gates.
- The two-state gate simulator cannot model a physical high-impedance bus.

## File Locations

```
lib/rhdl/codegen/netlist/
├── ir.rb           # Gate-level IR data structures
├── synthesis.rb    # CIRCT Synth pass selection and typed gate view
├── lower.rb        # Connectivity, state and memory cells
├── bit_vectors.rb  # Bus wiring and cell controls
├── primitives.rb   # Gate primitive definitions
└── toposort.rb     # Topological sorting

lib/rhdl/sim/native/netlist/
├── simulator.rb          # Runtime wrapper API
├── netlist_interpreter/  # Rust interpreter backend
├── netlist_jit/          # Rust JIT backend
└── netlist_compiler/     # Rust AOT compiler backend

export/gates/       # Generated JSON netlists
├── arithmetic/     # ALU, adders, multiplier, divider
├── combinational/  # Mux, demux, decoders, encoders
├── sequential/     # Registers, counters, flip-flops
├── gates/          # Logic gate primitives
└── cpu/            # CPU components
```

## See Also

- [Export Guide](export.md) - Verilog and gate-level export overview
- [Components Reference](components.md) - Full component library
- [Diagrams](diagrams.md) - Gate-level diagram generation
