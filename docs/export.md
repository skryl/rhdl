# Export Guide

This document covers exporting RHDL components to Verilog and gate-level netlists.

Install the [CIRCT toolchain](circt.md) before generating Verilog or netlists.
Both paths elaborate a verified design. Verilog export uses `firtool`. Gate
synthesis projects the specialized, flattened operations to primitive gates.

## Verilog Export

### Supported Subset

The export pipeline supports a focused subset of the RHDL DSL:

- Ports (input/output/inout) with explicit widths
- Internal registers declared via `signal`
- Continuous assignments (`assign`)
- Combinational processes with `if`/`else` and sequential assignments
- Clocked processes with `if`/`else` and sequential assignments
- Expressions:
  - Bitwise ops: `&`, `|`, `^`, `~`
  - Arithmetic: `+` and `-`
  - Shifts: `<<`, `>>`
  - Comparisons: `==`, `!=`, `<`, `>`, `<=`, `>=`
  - Concatenation and replication
  - Conditional/mux (via `assign` with a condition or `if`/`else` in a process)

Anything outside this subset will raise an error during lowering.

### Basic Usage

```ruby
require 'rhdl'

# Export a component instance to Verilog
component = MyComponent.new
verilog_code = RHDL::Codegen.verilog(component)

# Or use the class method
verilog_code = MyComponent.to_verilog

# Write directly to file
RHDL::Codegen.write_verilog(component, path: 'output.v')

# Batch export all discovered components
RHDL::Codegen.export_all_to_files('export/verilog/')
```

### Signal Naming Rules

RHDL escapes identifiers for MLIR and lets firtool choose legal Verilog
names. Preserve the names in the emitted module interface when writing a
test harness. Suffixes such as `_fir` can be part of a user-defined name.

### Vector Conventions

- Verilog uses `[W-1:0]`
- Width 1 is emitted as a scalar port

### Clock/Reset Semantics

- Clocked processes use `posedge clk` in Verilog
- Synchronous reset and enable can be expressed with `if`/`else` inside the clocked process

### Output Directory

All generated HDL files are placed in `/export/verilog/`.

### CLI Commands

```bash
rhdl export --all
rhdl export --all --scope lib
rhdl export --lang verilog --out ./out RHDL::HDL::Counter
rhdl export --clean
```

### Running Export Tests

Verilog export tests require Icarus Verilog (`iverilog` and `vvp`). If the toolchain is missing, specs are skipped automatically.

```bash
bundle exec rspec spec/rhdl/codegen/export_verilog_spec.rb
```

---

## Gate-Level Synthesis

The gate-level backend flattens simulation components into a gate IR (`RHDL::Codegen::Netlist::IR`) with dense 1-bit net indices and primitive gates.

### Overview

- Multi-bit buses are bit-blasted into per-bit nets
- The lowering pass flattens connections and emits primitive gates plus DFFs
- Native backends evaluate gates in topological order with packed 64-lane bitmasks
- Supported backends: `:interpreter`, `:jit`, `:compiler`

### Key Files

| File | Description |
|------|-------------|
| `lib/rhdl/codegen/netlist/ir.rb` | Gate-level IR and JSON serialization |
| `lib/rhdl/codegen/netlist/lower.rb` | Lowering pass from HDL components into IR |
| `lib/rhdl/codegen/netlist/toposort.rb` | Topological scheduling for gate evaluation |
| `lib/rhdl/sim/native/netlist/simulator.rb` | Runtime simulator wrapper for interpreter/JIT/compiler backends |

### Basic Usage

```ruby
components = [RHDL::HDL::FullAdder.new('fa')]
# connect components via RHDL::HDL::SimComponent.connect as needed
sim = RHDL::Sim.gate_level(components, backend: :interpreter, lanes: 64, name: 'demo')

sim.poke('fa.a', 0xffff_ffff_ffff_ffff)
sim.poke('fa.b', 0x0)
sim.poke('fa.cin', 0x0)
sim.evaluate
sum_mask = sim.peek('fa.sum')
```

### Netlist Dumping

To dump a netlist JSON for debugging:

```bash
RHDL_DUMP_NETLIST=1 bundle exec rspec
```

The netlist will be written to `tmp/netlists/<name>.json`.

### Supported Components (53 total)

**Gates (13):**
`NotGate`, `Buffer`, `AndGate`, `OrGate`, `XorGate`, `NandGate`, `NorGate`, `XnorGate`, `TristateBuffer`, `BitwiseAnd`, `BitwiseOr`, `BitwiseXor`, `BitwiseNot`

**Sequential (12):**
`DFlipFlop`, `DFlipFlopAsync`, `TFlipFlop`, `JKFlipFlop`, `SRFlipFlop`, `SRLatch`, `Register`, `RegisterLoad`, `ShiftRegister`, `Counter`, `ProgramCounter`, `StackPointer`

**Arithmetic (10):**
`HalfAdder`, `FullAdder`, `RippleCarryAdder`, `Subtractor`, `AddSub`, `Comparator`, `IncDec`, `Multiplier`, `Divider`, `ALU`

**Combinational (16):**
`Mux2`, `Mux4`, `Mux8`, `MuxN`, `Demux2`, `Demux4`, `Decoder2to4`, `Decoder3to8`, `DecoderN`, `Encoder4to2`, `Encoder8to3`, `ZeroDetect`, `SignExtend`, `ZeroExtend`, `BitReverse`, `PopCount`, `LZCount`, `BarrelShifter`

**CPU (2):**
`InstructionDecoder`, `SynthDatapath` (hierarchical composition of decoder, ALU, PC, register)

### CLI Commands

```bash
rhdl gates --export   # Export all supported components to gate-level JSON netlists
rhdl gates --simcpu   # Export SimCPU datapath components
rhdl gates --stats    # Show synthesis statistics (gate counts per component)
rhdl gates --clean    # Clean gate-level output directory
```

Output files are written to `/export/gates/` with JSON netlists and TXT summaries.

### Example Statistics

```
cpu/synth_datapath: 505 gates, 24 DFFs, 697 nets
arithmetic/alu: 187 gates, 0 DFFs, 208 nets
arithmetic/divider: 183 gates, 0 DFFs, 191 nets
combinational/barrel_shifter: 167 gates, 0 DFFs, 181 nets
cpu/instruction_decoder: 160 gates, 0 DFFs, 169 nets
arithmetic/multiplier: 131 gates, 0 DFFs, 139 nets
```

### Primitive Gates

The gate-level IR uses these primitives:

| Primitive | Description |
|-----------|-------------|
| AND | 2-input AND gate |
| OR | 2-input OR gate |
| XOR | 2-input XOR gate |
| NOT | Inverter |
| MUX | 2-to-1 multiplexer |
| BUF | Buffer |
| CONST | Constant 0 or 1 |
| DFF | D flip-flop |

### Limitations

- DFF reset/enable are modeled on tick boundaries for parity with the synchronous simulator flow
- Native gate-level runtime backends require built extensions (`rake native:build`)
- Memory components (RAM, ROM, RegisterFile, FIFO, Stack) use placeholder implementations for gate-level

## See Also

- [DSL Guide](dsl.md) - DSL reference for components
- [Components Reference](components.md) - All HDL components
- [8-bit CPU](8bit_cpu.md) - CPU implementation details
