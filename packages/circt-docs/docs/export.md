# Export Guide

This document covers exporting RHDL components to Verilog and gate-level netlists.

[Set up the workspace](circt.md#set-up-the-workspace) and install the
[CIRCT toolchain](circt.md#install-the-compiler) before generating Verilog or netlists.
Both paths elaborate a verified design. Verilog export uses `firtool`. Gate
synthesis projects the specialized, flattened operations to primitive gates.

## Verilog Export

### Supported Subset

Define ports, wires, child instances, memories and registers with the
[RHDL DSL](dsl.md). Use `behavior` for combinational outputs and
`sequential` for clocked state. A custom Ruby `propagate` method runs in
the reference simulator. The compiler needs the hardware behavior expressed
in the DSL to export it.

### Basic Usage

```ruby
require 'rhdl'

design = RHDL::HDL::Counter.to_circt_design(top_name: 'counter')
File.write('counter.mlir', design.mlir)
RHDL::Codegen.write_verilog(design, path: 'counter.v')
```

Use `RHDL::HDL::Counter.to_verilog` for a string with the default module
name, or pass a component instance to `RHDL::Codegen.verilog` to preserve
its parameters. `design.mlir` includes every child definition. Class-level
`to_ir` and `to_mlir` return the top module's text.

### Signal Naming Rules

RHDL escapes identifiers for MLIR and lets firtool choose legal Verilog
names. Preserve the names in the emitted module interface when writing a
test harness. Suffixes such as `_fir` can be part of a user-defined name.

### Vector Conventions

- Verilog uses `[W-1:0]`
- Width 1 is emitted as a scalar port

### Clock/Reset Semantics

Clocked state follows its declared clock, reset and enable. Use the named
ports in the generated Verilog when writing testbenches.

### Output Directory

A batch export defaults to `export/verilog/`. Choose a directory with `--out DIR`.

### CLI Commands

```bash
rhdl export --all
rhdl export --all --scope lib
rhdl export --lang verilog --out ./out RHDL::HDL::Counter
rhdl export --clean
```

### Running Export Tests

Install Icarus Verilog (`iverilog` and `vvp`) for the Verilog simulation checks.

```bash
bundle exec rspec spec/rhdl/codegen/export_verilog_spec.rb
```

---

## Gate-Level Synthesis

The gate-level backend runs CIRCT Synth on a private copy of a verified
design and translates the result to
`RHDL::Codegen::Netlist::IR` with dense one-bit net indices and primitive gates.

### Overview

- Multi-bit buses are bit-blasted into per-bit nets
- The adapter connects instances, logic primitives, flip-flops and memory cells
- Native backends evaluate gates in topological order with packed 64-lane bitmasks
- Supported backends: `:interpreter`, `:jit`, `:compiler`

### Key Files

| File | Description |
|------|-------------|
| `lib/rhdl/codegen/netlist/ir.rb` | Gate-level IR and JSON serialization |
| `lib/rhdl/codegen/netlist/synthesis.rb` | CIRCT Synth passes and the typed network |
| `lib/rhdl/codegen/netlist/lower.rb` | Net connectivity and state cells |
| `lib/rhdl/codegen/netlist/toposort.rb` | Topological scheduling for gate evaluation |
| `lib/rhdl/sim/native/netlist/simulator.rb` | Runtime simulator wrapper for interpreter/JIT/compiler backends |

### Basic Usage

```ruby
require 'rhdl'

design = RHDL::HDL::FullAdder.to_circt_design(top_name: 'fa')
sim = RHDL::Sim.gate_level(design, backend: :interpreter, lanes: 4)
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

Each bit in a mask selects one of the four independent simulations.
The input masks above cover every pair of one-bit operands with zero carry-in.

### Netlist Dumping

Set `RHDL_DUMP_NETLIST` to save generated gate netlists while testing.

```bash
RHDL_DUMP_NETLIST=1 bundle exec rspec spec/rhdl/codegen/netlist_design_spec.rb
```

The netlist will be written to `tmp/netlists/<name>.json`.

### Supported Components

The CLI exports a configured set of gates, sequential components,
arithmetic and combinational circuits, plus the 8-bit CPU and instruction
decoder. The [gate-level guide](gate_level_backend.md) covers custom
designs and loading a saved netlist.

### CLI Commands

```bash
rhdl gates --export   # Export all supported components to gate-level JSON netlists
rhdl gates --simcpu   # Export SimCPU datapath components
rhdl gates --stats    # Show synthesis statistics (gate counts per component)
rhdl gates --clean    # Clean gate-level output directory
```

The batch export writes JSON netlists and text summaries under
`export/gates/`. `--simcpu` writes only the four CPU component JSON files.
Use `--stats` to see the counts for the current checkout.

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

- Native gate-level runtime backends require built extensions (`bundle exec rake native:build`).
- Writable memories expand to flip-flops and address logic. Prefer small memories for gate-level tests.
- State maintained outside the CIRCT design cannot be lowered to gates.

## See Also

- [DSL Guide](dsl.md) - DSL reference for components
- [Components Reference](components.md) - All HDL components
- [8-bit CPU](8bit_cpu.md) - CPU implementation details
