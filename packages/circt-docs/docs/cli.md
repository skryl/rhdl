# RHDL Command Line Interface

The `rhdl` command provides a unified interface for working with RHDL components, including interactive debugging, diagram generation, import/export workflows, gate-level synthesis, and example emulators.

## Installation

Use Bundler in the [RHDL workspace](circt.md#set-up-the-workspace) to run
the CLI that matches the source. If the workspace is already initialized,
start with `bundle install` in its root directory.

```bash
git clone --branch codex/circt-reorg https://github.com/skryl/rhdl.git
cd rhdl
bundle install
bundle exec rhdl --help
```

Prefix the examples below with `bundle exec`. Install the
[pinned CIRCT tools](circt.md#install-the-compiler) to compile new designs
for export, native simulation, schematics or gate synthesis. The Ruby
reference simulator, saved models and compatible runtime JSON can run
without CIRCT. Native execution requires the selected runtime.

```bash
bundle exec rake native:build native:check
```

Native builds use `cargo build --locked --release`. Each crate ships its
own `Cargo.lock` beside `Cargo.toml`. When changing a Rust dependency, update
and commit the corresponding lockfile with the manifest.

## Commands Overview

| Command | Description |
|---------|-------------|
| `tui` | Launch interactive TUI debugger |
| `diagram` | Generate circuit diagrams |
| `export` | Export components to Verilog |
| `import` | Import Verilog, mixed Verilog+VHDL, or CIRCT MLIR and raise to RHDL DSL |
| `gates` | Gate-level synthesis |
| `examples` | Run MOS 6502, Apple II, Game Boy, RISC-V, AO486 and SPARC64 workflows |
| `disk` | Disk image utilities |
| `generate` | Generate diagrams and HDL exports |
| `clean` | Clean generated artifacts and local build temps |
| `regenerate` | Clean then regenerate outputs |
| `hygiene` | Run repository hygiene checks |

---

## Generate/Clean/Hygiene Commands

### Usage

```bash
rhdl generate
rhdl clean
rhdl regenerate
rhdl hygiene
```

### Notes

`rhdl clean` removes generated outputs plus local build/temp artifacts, including:

- simulator build dirs (`.verilator_build*`, `.arcilator_build*`, `.hdl_build`)
- web build outputs (`web/dist`, generated `web/build/*`, `web/test-results`)
- local temp dirs (`tmp`, `.tmp`)

## TUI Command

Launch the interactive Terminal User Interface debugger for HDL components.

### Usage

```bash
rhdl tui [options] <ComponentRef>
```

### Component References

Components can be specified in two ways:

1. **Short path**: `category/component_name` (e.g., `sequential/counter`)
2. **Full class reference**: `RHDL::HDL::ClassName` (e.g., `RHDL::HDL::Counter`)

### Options

| Option | Description |
|--------|-------------|
| `--signals TYPE` | Signals to display: `all`, `inputs`, `outputs`, or comma-separated list |
| `--format FORMAT` | Signal display format: `auto`, `binary`, `hex`, `decimal`, `signed` |
| `--list` | List all available components |
| `-h, --help` | Show help |

### Examples

```bash
# Launch TUI with a counter
rhdl tui sequential/counter

# Debug an ALU, show only inputs
rhdl tui RHDL::HDL::ALU --signals inputs

# Debug with specific signals in hex format
rhdl tui arithmetic/alu_8bit --signals a,b,result --format hex

# List all available components
rhdl tui --list
```

### Keyboard Controls

| Key | Action |
|-----|--------|
| `Space` | Step one cycle |
| `n` | Step half cycle |
| `r` | Run simulation continuously |
| `s` | Stop/pause simulation |
| `R` | Reset simulation |
| `c` | Continue until breakpoint |
| `w` | Add watchpoint |
| `b` | Add breakpoint |
| `j` / `k` | Scroll signals up/down |
| `↑` / `↓` | Scroll signals up/down |
| `:` | Enter command mode |
| `h` / `?` | Show help |
| `q` | Quit |

### Command Mode

Press `:` to enter command mode. Available commands:

| Command | Description |
|---------|-------------|
| `run [n]` | Run n cycles (default: continuous) |
| `step` | Single step |
| `watch <signal> [type]` | Add watchpoint (types: `change`, `equals`, `rising_edge`, `falling_edge`) |
| `break [cycle]` | Add breakpoint at cycle |
| `delete <id>` | Delete breakpoint by ID |
| `clear [breaks\|waves\|log]` | Clear breakpoints, waveforms, or log |
| `set <signal> <value>` | Set signal value (supports `0x`, `0b`, `0o` prefixes) |
| `print <signal>` | Print signal value |
| `list` | List all signals |
| `export <file>` | Export VCD waveform file |
| `help` | Show help |
| `quit` | Exit TUI |

### TUI Layout

```
┌─────────── Signals ──────────┐┌─────────── Waveform ──────────┐
│ signal.name    value         ││ sig │▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄│
│ counter.q      0x2A (42)     ││ clk │▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄│
└──────────────────────────────┘└────────────────────────────────┘
┌─────────── Console ──────────┐┌──────── Breakpoints ──────────┐
│ 12:34:56 Simulation started  ││ ● #1 signal changes (hits: 5) │
│ 12:34:57 Breakpoint hit      ││ ○ #2 cycle == 100 (hits: 0)   │
└──────────────────────────────┘└────────────────────────────────┘
 ▶ RUNNING │ T:42 C:42                    h:Help q:Quit Space:Step
```

---

## Diagram Command

Generate circuit diagrams for HDL components in various formats.

### Usage

```bash
rhdl diagram [options] [ComponentRef]
```

### Options

| Option | Description |
|--------|-------------|
| `--all` | Generate diagrams for all components |
| `--mode MODE` | Batch mode: `component`, `hierarchical`, `gate`, or `all` |
| `--clean` | Clean all generated diagrams |
| `--level LEVEL` | Single component level: `component`, `hierarchy`, `netlist`, `gate` |
| `--depth DEPTH` | Hierarchy depth: number or `all` |
| `--bit-blasted` | Bit-blast gate-level nets |
| `--format FORMAT` | Output format: `svg`, `png`, `dot` |
| `--out DIR` | Output directory (default: `diagrams`) |
| `-h, --help` | Show help |

### Examples

```bash
# Generate all diagrams in all modes
rhdl diagram --all

# Generate only component-level diagrams
rhdl diagram --all --mode component

# Generate only gate-level diagrams
rhdl diagram --all --mode gate

# Generate diagram for a single component
rhdl diagram RHDL::HDL::ALU --level component --format svg

# Generate hierarchical diagram with full depth
rhdl diagram RHDL::HDL::CPU::CPU --level hierarchy --depth all

# Clean generated diagrams
rhdl diagram --clean
```

### Diagram Modes

| Mode | Description |
|------|-------------|
| `component` | Simple block diagrams showing inputs/outputs |
| `hierarchical` | Detailed schematics with internal subcomponents |
| `gate` | Gate-level netlist showing primitive gates and flip-flops |

### Output Formats

| Format | Description |
|--------|-------------|
| `svg` | Scalable Vector Graphics (default) |
| `png` | Portable Network Graphics (requires Graphviz) |
| `dot` | Graphviz DOT format for custom rendering |

---

## Export Command

Compile RHDL components to verified CIRCT MLIR and use `firtool` to
export the hierarchy. A failed batch export returns a nonzero exit status.

### Usage

```bash
rhdl export [options] [ComponentRef]
```

### Options

| Option | Description |
|--------|-------------|
| `--all` | Export all components |
| `--scope SCOPE` | Batch scope: `all`, `lib`, or `examples` |
| `--clean` | Clean all generated HDL files |
| `--lang LANG` | Target language: `verilog` |
| `--tool CMD` | Verilog exporter, defaults to the pinned `firtool` |
| `--tool-arg ARG` | Extra tool arg (repeatable) |
| `--out DIR` | Output directory |
| `--top NAME` | Override top module/entity name |
| `-h, --help` | Show help |

### Examples

```bash
# Export all components to Verilog
rhdl export --all

# Write library components to a separate directory
rhdl export --all --scope lib --out ./library

# Export only examples/ components
rhdl export --all --scope examples

# Export a single component
rhdl export --lang verilog --out ./output RHDL::HDL::Counter

# Export via firtool explicitly
rhdl export --lang verilog --tool firtool --out ./output RHDL::HDL::Counter

# Export with custom top module name
rhdl export --lang verilog --out ./output --top my_counter RHDL::HDL::Counter

# Clean generated files
rhdl export --clean
```

### Output directory

Batch export defaults to `export/verilog/`. Pass `--out DIR` to choose a
different destination. The `lib` scope includes combinational, sequential
and memory components. The `examples` scope includes the 8-bit CPU and
the selected MOS 6502 modules. A full batch uses the same relative paths
as the two scopes.

```text
export/verilog/
├── and_gate.v
├── counter.v
├── ram.v
├── register_load.v
├── cpu/
│   ├── cpu.v
│   └── instruction_decoder.v
└── mos6502/
    ├── mos6502_alu.v
    └── mos6502_memory.v
```

---

## Import Command

Import Verilog, mixed Verilog+VHDL, or CIRCT MLIR and raise to RHDL DSL source files.

The [pinned CIRCT distribution](circt.md) provides `circt-verilog` for
Verilog input and `firtool` for normalized Verilog output. Mixed imports use
GHDL to synthesize VHDL entities before Verilog elaboration. For a mixed
design the report identifies the staged Verilog tree, core MLIR, firtool
output and normalized Verilog. Ruby raising and normalized Verilog share the
same core MLIR. Use `--top` to select the root of a multi-module design.
Use `--no-raise` to stop before generating Ruby. The [compiler API](circt.md#extending-the-toolchain)
can compile external MLIR or bytecode directly into a model.

### Usage

```bash
rhdl import [options]
```

### Options

| Option | Description |
|--------|-------------|
| `--mode MODE` | Import mode: `verilog`, `mixed`, or `circt` |
| `--input FILE` | Input file (`.v/.sv` for verilog mode, top source file for mixed autoscan mode, `.mlir` for circt mode) |
| `--manifest FILE` | Mixed mode: YAML/JSON manifest describing source files/top/include/defines |
| `--out DIR` | Output directory |
| `--mlir-out FILE` | Verilog/mixed mode: write intermediate CIRCT MLIR path |
| `--tool-arg ARG` | Verilog/mixed mode: extra `circt-verilog` arg (repeatable) |
| `--[no-]strict` | Enable strict no-skip import + strict raise checks (default: enabled) |
| `--extern NAME` | Declare unresolved external module boundary (repeatable) |
| `--report FILE` | Write import report JSON (default: `<out>/import_report.json`) |
| `--[no-]raise` | Generate Ruby components from CIRCT MLIR (enabled by default) |
| `--[no-]format` | Format generated Ruby with RuboCop (disabled by default) |
| `--top NAME` | Optional top module for CIRCT->DSL raise |
| `-h, --help` | Show help |

### Examples

```bash
# Verilog -> circt-verilog -> CIRCT MLIR -> RHDL DSL
rhdl import --mode verilog --input ./cpu.v --out ./generated

# Mixed Verilog+VHDL via manifest -> staged Verilog -> circt-verilog -> CIRCT MLIR -> RHDL DSL
rhdl import --mode mixed --manifest ./import.yml --out ./generated

# Mixed autoscan fallback (top file required when manifest is omitted)
rhdl import --mode mixed --input ./rtl/top.sv --top top --out ./generated

# Verilog -> CIRCT MLIR only (skip raising)
rhdl import --mode verilog --input ./cpu.v --out ./generated --no-raise

# CIRCT MLIR -> RHDL DSL
rhdl import --mode circt --input ./cpu.mlir --out ./generated

# Strict top-closure import with explicit extern boundary + report
rhdl import --mode circt --input ./soc.mlir --out ./generated --top soc_top --extern pll --extern ddr_phy --report ./generated/import_report.json

# Note: Verilog import uses circt-verilog in this flow.
# Mixed mode also requires ghdl for VHDL analyze/synth conversion.
```

### Mixed Import Manifest (YAML/JSON)

```yaml
version: 1
top:
  name: top
  language: verilog # verilog|vhdl
  file: rtl/top.sv
  library: work      # optional, vhdl only
files:
  - path: rtl/top.sv
    language: verilog
  - path: rtl/leaf.vhd
    language: vhdl
    library: work
include_dirs:
  - rtl/include
defines:
  WIDTH: "32"
vhdl:
  standard: "08" # default
  workdir: tmp/ghdl_work # optional
```

### Export and reimport an adder

```bash
rhdl export --lang verilog --out ./output --top adder RHDL::HDL::FullAdder
rhdl import --mode verilog --input ./output/adder.v --top adder --out ./raised
```

The second command parses the emitted Verilog with `circt-verilog` and
raises it to Ruby. Inspect `raised/import_report.json` for import and raise
diagnostics. `--no-raise` stops before generating the Ruby components.

To check that the raised Ruby can regenerate the design, run this from
the same directory. The new file comes from a fresh elaboration of
`Adder`. The imported MLIR remains in `raised/adder.core.mlir`.

```ruby
require 'rhdl'
require_relative 'raised/adder'

design = Adder.to_circt_design(top_name: 'adder', fresh: true)
File.write('raised/adder.rhdl.mlir', design.mlir)
```

---

## Examples GameBoy Command

The default command compiles the handwritten Game Boy in
`examples/gameboy/hdl` with `--mode ir --sim compile`. For a replay on
imported hardware, initialize the reference submodule and run the import
first. The [Game Boy guide](gameboy.md) covers setup, controller input and
the [Prince of Persia regression](gameboy.md#prince-of-persia-gameplay).

### Usage

```bash
rhdl examples gameboy [options] [rom.gb]
rhdl examples gameboy import --out DIR [options]
```

### Examples

```bash
# Handwritten design using native IR or Verilator
rhdl examples gameboy --pop
rhdl examples gameboy --mode verilog --use-rhdl-source --pop

# Import the reference design and run Verilator on RHDL's export
git submodule update --init --recursive -- examples/gameboy/reference
rhdl examples gameboy import --out examples/gameboy/import
rhdl examples gameboy --mode verilog --source examples/gameboy/import --top Gameboy --use-rhdl-source --pop

# Run Verilator on the staged reference for comparison
rhdl examples gameboy --mode verilog --source examples/gameboy/import --use-staged-source --pop

# Keep the mixed-import workspace for debugging
rhdl examples gameboy import --out ./gb-debug --workspace tmp/gameboy_ws --keep-workspace
```

`--use-rhdl-source` exports the selected Ruby components, including raised
Ruby for the import tree. `--use-staged-source` runs staged HDL directly.
`--use-normalized-source` selects Verilog derived from the saved CIRCT core.
The simplified `--mode ruby` runner models display timing without executing
cartridge instructions. `--demo` enables the LCD and idles.

### `import` options

| Option | Description |
|--------|-------------|
| `--out DIR` | Required output directory for raised DSL |
| `--workspace DIR` | Workspace directory for intermediate artifacts |
| `--reference-root DIR` | Override the Game Boy reference tree root |
| `--qip FILE` | Override the Quartus QIP manifest path |
| `--top NAME` | Top module name override (default: `gb`) |
| `--top-file FILE` | Override the top source file (default: `examples/gameboy/reference/rtl/gb.v`) |
| `--strategy STRATEGY` | Import strategy (default: `mixed`) |
| `--[no-]keep-structure` | Preserve the reference directory layout (enabled by default) |
| `--keep-workspace` | Keep workspace artifacts after import |
| `--[no-]clean` | Clean existing output directory contents before writing (default: enabled) |
| `--[no-]auto-stub-modules` | Apply the simulation-safe Game Boy stub profile for wrapper-disabled subsystems |
| `--[no-]strict` | Treat import issues as failures (default: enabled) |

---

## Examples AO486 Command

Run the AO486 CPU-top environment or its CIRCT import and parity checks.
Initialize the reference tree with
`git submodule update --init --recursive -- examples/ao486/reference`.

### Usage

```bash
rhdl examples ao486 [run options]
rhdl examples ao486 <subcommand> [options]
```

### Default run options

| Option | Description |
|--------|-------------|
| `-m`, `--mode TYPE` | Simulation mode: `ir` (default), `verilog`, `circt` |
| `--sim TYPE` | IR simulator backend: `compile` (default), `interpret`, `jit` |
| `--bios` | Load BIOS ROMs from `examples/ao486/software/rom` |
| `--dos` | Load the patched verbose MS-DOS 6.22 boot disk from `examples/ao486/software/bin` |
| `--dos-disk1 FILE` | Load `FILE` as the primary floppy image in slot 0 |
| `--dos-disk2 FILE` | Preload `FILE` as the secondary floppy image in slot 1 for hot swapping |
| `--headless` | Print the guest screen once when the DOS prompt is stable. Run until Ctrl+C by default. |
| `--cycles N` | Stop after N cycles in headless mode. |
| `-s`, `--speed CYCLES` | Set cycles per frame. In headless mode this also limits the run when `--cycles` is omitted. |
| `-d`, `--debug` | Show boxed debug info below the AO486 display |

All three modes start from the same strict CPU import. The host supplies
the disk, I/O ports and timer interrupts. The guest BIOS advances its clock
when the CPU services IRQ0. Keyboard input is translated to BIOS keys for
INT 16h. Software polling the controller can read the corresponding scan
codes from port 60h. Reading through either interface consumes the key once.

### Subcommands

| Subcommand | Description |
|------------|-------------|
| `import` | Import `examples/ao486/reference/rtl/ao486/ao486.v` via CIRCT and regenerate raised DSL |
| `parity` | Run bounded Verilog (Verilator) vs raised RHDL parity harness |
| `verify` | Run importer + parity + CIRCT import-path verification specs |

### Examples

```bash
# Run the AO486 CPU-top on the Verilator-backed path
rhdl examples ao486 -m verilog --bios --dos --headless --cycles 100000

# Run the AO486 CPU-top on the Arcilator-backed path with debug output
rhdl examples ao486 -m circt --bios --dos -d -s 5000

# Preload the patched verbose MS-DOS 6.22 boot disk directly
rhdl examples ao486 -m verilog --bios --dos-disk1 examples/ao486/software/bin/msdos622_boot.img --headless --cycles 100000

# Regenerate examples/ao486/import from rtl/ao486/ao486.v
rhdl examples ao486 import --out examples/ao486/import

# Force a stubbed CPU-top baseline import
rhdl examples ao486 import --out examples/ao486/import --strategy stubbed

# Keep flat output (disable directory mirroring)
rhdl examples ao486 import --out examples/ao486/import --no-keep-structure

# Keep intermediate CIRCT/import workspace artifacts for debugging
rhdl examples ao486 import --out examples/ao486/import --workspace tmp/ao486_ws --keep-workspace

# Emit import diagnostics/report JSON for the default CPU-top tree import
rhdl examples ao486 import --out examples/ao486/import --report tmp/ao486_report.json

# Require the AO486 strict gate to pass
rhdl examples ao486 import --out examples/ao486/import --strict

# Run bounded parity checks
rhdl examples ao486 parity

# Run full AO486 verification bundle
rhdl examples ao486 verify
```

### `import` options

| Option | Description |
|--------|-------------|
| `--source FILE` | Override source Verilog path (default: `examples/ao486/reference/rtl/ao486/ao486.v`) |
| `--out DIR` | Output directory for raised DSL (required) |
| `--workspace DIR` | Workspace directory for intermediate artifacts |
| `--report FILE` | Write AO486 import report JSON to this path |
| `--top NAME` | Top module name override (default: `ao486`) |
| `--strategy STRATEGY` | Import strategy: `tree` (default) or `stubbed` (force top-level baseline) |
| `--[no-]fallback` | For `tree` strategy, fallback to `stubbed` if CIRCT import fails (default: disabled) |
| `--[no-]keep-structure` | Keep source Verilog directory structure in output DSL paths (default: enabled) |
| `--[no-]format` | Format generated Ruby with RuboCop (disabled by default) |
| `--[no-]strict` | Treat importer/raise issues as failures and keep AO486 strict gate enabled (default: disabled) |
| `--keep-workspace` | Keep workspace artifacts after import |
| `--[no-]clean` | Clean existing output directory contents before writing (default: enabled) |

---

## Examples SPARC64 Command

Import the SPARC64 W1 design or select an individual core. See the
[SPARC64 guide](https://github.com/skryl/rhdl/blob/codex/circt-reorg/examples/sparc64/README.md) for dependencies and
a dual-core workload using MLIR regenerated from the raised Ruby hierarchy.

### Usage

```bash
rhdl examples sparc64 <subcommand> [options]
```

### Subcommands

| Subcommand | Description |
|------------|-------------|
| `import` | Import the SPARC64 reference top and regenerate raised DSL |

### Examples

```bash
# Regenerate examples/sparc64/import from the default SPARC64 top
git submodule update --init --recursive -- examples/sparc64/reference
rhdl examples sparc64 import

# Keep staged import workspace artifacts for debugging
rhdl examples sparc64 import --workspace tmp/sparc64_ws --keep-workspace

# Override the imported top module explicitly
rhdl examples sparc64 import --top sparc --top-file examples/sparc64/reference/T1-CPU/rtl/sparc.v
```

### `import` options

| Option | Description |
|--------|-------------|
| `--out DIR` | Output directory for raised DSL (default: `examples/sparc64/import`) |
| `--workspace DIR` | Workspace directory for intermediate artifacts |
| `--reference-root DIR` | Override the SPARC64 reference tree root |
| `--top NAME` | Top module name override (default: `W1`) |
| `--top-file FILE` | Top source file override (default: `examples/sparc64/reference/Top/W1.v`) |
| `--[no-]keep-structure` | Keep source directory structure in output DSL paths (default: enabled) |
| `--[no-]strict` | Treat import issues as failures (default: enabled) |
| `--keep-workspace` | Keep workspace artifacts after import |
| `--[no-]clean` | Clean existing output directory contents before writing (default: enabled) |

---

## Gates Command

Lower verified CIRCT designs to primitive gates and flip-flops.

### Usage

```bash
rhdl gates [options]
```

### Options

| Option | Description |
|--------|-------------|
| `--export` | Export all components to JSON netlists (default) |
| `--simcpu` | Export SimCPU datapath components |
| `--stats` | Show gate-level synthesis statistics |
| `--clean` | Clean gate-level output |
| `-h, --help` | Show help |

### Examples

```bash
# Export all components to gate-level JSON
rhdl gates
rhdl gates --export

# Export CPU datapath components
rhdl gates --simcpu

# Show synthesis statistics
rhdl gates --stats

# Clean output
rhdl gates --clean
```

### Statistics and output files

`rhdl gates --stats` prints per-component gate, flip-flop and net counts.
`rhdl gates --export` writes a JSON netlist and a text summary per supported
component. For example, the counter produces `export/gates/sequential/counter.json`
and `export/gates/sequential/counter.txt`. The separate `--simcpu` export
writes four JSON files in `export/gates/cpu/` for the program counter
(`pc`), accumulator (`acc`), ALU (`alu`) and decoder (`decoder`).

---

## Examples Apple II Command

Run the Apple II terminal emulator with Ruby, a native IR or netlist
backend, Verilator, or Arcilator. The demo needs no external ROM.

```bash
rhdl examples apple2 --demo
rhdl examples apple2 --mode ir --sim compile --demo
rhdl examples apple2 --mode netlist --sim jit --demo
rhdl examples apple2 --mode verilog --karateka
rhdl examples apple2 --mode circt --demo
rhdl examples apple2 --help
```

| Option | Description |
|--------|-------------|
| `--mode TYPE` | `ruby` (default), `ir`, `netlist`, `verilog` or `circt` |
| `--sim TYPE` | Native backend for `ir` and `netlist`, one of `interpret`, `jit` or `compile` (default) |
| `--demo` | Load the built-in demo program |
| `--appleiigo` | Use the AppleIIGo ROM |
| `--karateka` | Load the Karateka memory dump |
| `--rom FILE`, `--disk FILE` | Select a ROM or a disk image |
| `--debug`, `--green`, `--audio` | Enable the debug display, green phosphor effect or speaker output |

The legacy `--mode hdl` option selects Ruby by default. With a native
`--sim` option it selects `ir`. See the [Apple II guide](apple2.md)
for ROMs, disk images and display settings.

---

## Available Components

Use `rhdl tui --list` for the complete list of component names.

### Gates
- `gates/not_gate`, `gates/and_gate`, `gates/and_gate_3input`, `gates/or_gate`, `gates/xor_gate`
- `gates/nand_gate`, `gates/nor_gate`, `gates/xnor_gate`
- `gates/buffer`, `gates/tristate_buffer`
- `gates/bitwise_and`, `gates/bitwise_or`, `gates/bitwise_xor`, `gates/bitwise_not`

### Sequential
- `sequential/d_flipflop`, `sequential/d_flipflop_async`, `sequential/t_flipflop`, `sequential/jk_flipflop`
- `sequential/sr_flipflop`, `sequential/sr_latch`
- `sequential/register_8bit`, `sequential/register_16bit`, `sequential/register_load`
- `sequential/shift_register`, `sequential/counter`
- `sequential/program_counter`, `sequential/stack_pointer`

### Arithmetic
- `arithmetic/half_adder`, `arithmetic/full_adder`, `arithmetic/ripple_carry_adder`
- `arithmetic/subtractor`, `arithmetic/addsub`
- `arithmetic/comparator`, `arithmetic/multiplier`, `arithmetic/divider`
- `arithmetic/incdec`, `arithmetic/alu_8bit`, `arithmetic/alu_16bit`

### Combinational
- `combinational/mux2`, `combinational/mux4`, `combinational/mux8`, `combinational/muxn`
- `combinational/demux2`, `combinational/demux4`
- `combinational/decoder_2to4`, `combinational/decoder_3to8`, `combinational/decoder_n`
- `combinational/encoder_4to2`, `combinational/encoder_8to3`
- `combinational/zero_detect`, `combinational/sign_extend`, `combinational/zero_extend`
- `combinational/barrel_shifter`, `combinational/bit_reverse`
- `combinational/popcount`, `combinational/lzcount`

### Memory
- `memory/ram`, `memory/ram_64k`, `memory/dual_port_ram`
- `memory/rom`, `memory/register_file`
- `memory/stack`, `memory/fifo`

### CPU
- `cpu/instruction_decoder`, `cpu/accumulator`, `cpu/cpu`

---

## Environment Variables

| Variable | Description |
|----------|-------------|
| `RHDL_BENCH_LANES` | Number of SIMD lanes for gate-level benchmarks (default: 64) |
| `RHDL_BENCH_CYCLES` | Number of cycles for benchmarks (default: 100000) |

---

## See Also

- [Debugging Guide](debugging.md) - Detailed TUI and debugging documentation
- [Diagrams Guide](diagrams.md) - Diagram generation details
- [Export Guide](export.md) - Verilog export details
- [Components Reference](components.md) - Complete component documentation
