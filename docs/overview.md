# RHDL HDL Framework Overview

RHDL lets you describe digital circuits in Ruby, run them directly and
compile the same hardware into a verified [CIRCT design](circt.md).

## Architecture

```text
Ruby components (lib/rhdl/dsl and lib/rhdl/hdl)
  ├── Ruby reference simulation (lib/rhdl/sim)
  └── Elaborate the hierarchy and verify CIRCT MLIR (lib/rhdl/codegen/circt)
        ├── firtool → Verilog
        ├── runtime JSON → native IR simulator
        ├── gate netlist → native netlist simulator
        └── schematic → diagram
```

The [import CLI](cli.md#import-command) also accepts Verilog, mixed-language
sources or MLIR. Raising generates Ruby components. Compiling the raised
classes with `fresh: true` regenerates the hierarchy from those components.
The [Game Boy example](gameboy.md) shows how to compare handwritten and
imported implementations.

Install the [pinned compiler](circt.md#install-the-compiler) before compiling
a new design. The reference simulation examples below need only Ruby and
the project gems. Reusing a compatible native runtime JSON file requires
the matching native backend and no CIRCT tools.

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
