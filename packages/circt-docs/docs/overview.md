# RHDL HDL Framework Overview

RHDL lets you describe digital circuits in Ruby, run them directly and
compile the same hardware into a verified [CIRCT design](circt.md).

[Set up the RHDL workspace](circt.md#set-up-the-workspace) to run the examples
in these guides. Paths such as `lib/` and `examples/` are relative to its
root. For a standalone Ruby shell, see the
[Ruby SDK](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rb/README.md#start-with-the-ruby-interpreter).

## Architecture

The Ruby interpreter runs a component directly. Every compiled path starts
with a verified, hierarchical module. The arrows show where the compiler,
individual backends and interactive runtimes take over.

```mermaid
flowchart TD
  Ruby[Ruby DSL] --> Pure[Dependency-free Ruby simulation]
  Ruby --> Elab[Elaborate parameters and memories]
  Elab --> HW
  SV[SystemVerilog] --> SVTool[circt-verilog and LLHD normalization]
  VHDL[Mixed VHDL and Verilog] --> GHDL[GHDL staging]
  GHDL --> SVTool
  SVTool --> HW
  Other[External MLIR or bytecode emitter] --> HW
  HW[Verified CIRCT HW, Comb, Seq module] --> Inspect[Hierarchy, locations and schematics]
  HW --> Raise[Optional editable Ruby source]
  Raise -->|fresh elaboration| Elab
  HW --> Words[Rust binary plan]
  HW --> ARC[Arcilator and LLVM]
  HW --> RTL[firtool Verilog]
  RTL --> VL[Verilator]
  HW --> Gates[CIRCT Synth and state cells]
  Gates --> Lanes[Gate netlist and lane simulation]
  HW --> Custom[Registered backend]
  Words --> Engines[Interpreter, JIT, compiler]
  Engines --> Session[Native model and simulation session]
  ARC --> Session
  VL --> Session
  Custom --> Session
  Words --> WASM[Host-built WebAssembly models]
  ARC --> WASM
  VL --> WASM
  WASM --> Worker[Simulation worker]
  Worker --> UI[Display, inputs and debugging]
```

The [frontend and backend contracts](circt.md#extending-the-toolchain)
use the same design for every source language. Raising is optional.
The [Game Boy comparison](gameboy.md#prince-of-persia-gameplay) tests both
direct import and a clean compile of the generated Ruby.

Install the [pinned compiler](circt.md#install-the-compiler) to build a new
design. A saved model needs its matching runtime. To run a Ruby component
without loading the compiler or project gems, use
`RHDL_MINIMAL_RUNTIME=1 ruby --disable-gems -Ilib` from the workspace root and
require `rhdl` plus the component definition.

## Key Concepts

### Signal Values

Ruby signals have a fixed width. Integers are masked to that width.
`RHDL::Sim::SignalValue` also represents unknown (`X`) and high-impedance
(`Z`) states. Its integer conversion returns zero for both special states.

### Wires

Use `RHDL::Sim::Wire` to carry a signal between components.

```ruby
require 'rhdl'

wire = RHDL::Sim::Wire.new('data', width: 8)
wire.set(0x142)
p wire.get  # => 66
```

### Components

Declare ports and describe the combinational outputs with a `behavior` block.

```ruby
require 'rhdl'

class MyGate < RHDL::Sim::Component
  input :a
  input :b
  output :y

  behavior do
    y <= a & b
  end
end
```

### Sequential Components

Declare a clock, reset and reset values for state that updates on a clock edge.

```ruby
require 'rhdl'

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

## Simulation Flow

1. **Create components** with their ports defined
2. **Connect components** by linking output wires to input wires
3. **Set inputs** on the top-level component
4. **Propagate** to compute outputs
5. **Clock** sequential components to update state

### Example: Simple Circuit

```ruby
require 'rhdl'

# Create an AND gate
and_gate = RHDL::HDL::AndGate.new("my_and")

# Set inputs
and_gate.set_input(:a0, 1)
and_gate.set_input(:a1, 1)

# Propagate to compute output
and_gate.propagate

# Read output
and_gate.get_output(:y)  # => 1
```

### Example: Clocked Register

```ruby
require 'rhdl'

reg = RHDL::HDL::Register.new("my_reg", width: 8)

# Set data and enable
reg.set_input(:d, 0x42)
reg.set_input(:en, 1)
reg.set_input(:rst, 0)

# Clock cycle (low then high)
reg.set_input(:clk, 0)
reg.propagate
reg.set_input(:clk, 1)
reg.propagate

# Read output
reg.get_output(:q)  # => 0x42
```

## Using the Simulator

Connect a clock to the register and let the simulator drive its edges.

```ruby
require 'rhdl'

sim = RHDL::Sim::Simulator.new
clk = sim.add_clock(RHDL::Sim::Clock.new('clk'))
reg = sim.add_component(RHDL::HDL::Register.new('reg', width: 8))
RHDL::Sim::Component.connect(clk, reg.inputs.fetch(:clk))
reg.set_input(:rst, 0)
reg.set_input(:d, 0x42)
reg.set_input(:en, 1)
sim.run(1)
p reg.get_output(:q)  # => 66
```

## Component Categories

| Category | Components |
|----------|------------|
| **Gates** | AND, OR, XOR, NOT, NAND, NOR, XNOR, Buffer, Tristate |
| **Bitwise** | BitwiseAnd, BitwiseOr, BitwiseXor, BitwiseNot |
| **Flip-flops** | DFlipFlop, DFlipFlopAsync, TFlipFlop, JKFlipFlop, SRFlipFlop, SRLatch |
| **Registers** | Register, RegisterLoad, ShiftRegister, Counter, ProgramCounter, StackPointer |
| **Arithmetic** | HalfAdder, FullAdder, RippleCarryAdder, Subtractor, AddSub, Comparator, Multiplier, Divider, IncDec, ALU |
| **Combinational** | Mux2, Mux4, Mux8, MuxN, Demux2, Demux4, Decoder2to4, Decoder3to8, DecoderN, Encoder4to2, Encoder8to3, ZeroDetect, SignExtend, ZeroExtend, BarrelShifter, BitReverse, PopCount, LZCount |
| **Memory** | RAM, DualPortRAM, ROM, RegisterFile, Stack, FIFO |

## Next Steps

- See [Components Reference](components.md) for detailed component documentation
- See [8-bit CPU](8bit_cpu.md) for CPU implementation details
- See [Simulation](simulation.md) for advanced simulation topics
