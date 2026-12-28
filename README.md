[![Build and Test](https://github.com/skryl/rhdl/actions/workflows/tests.yml/badge.svg?branch=master)](https://github.com/skryl/rhdl/actions/workflows/tests.yml)

```
    ____  __  ______  __
   / __ \/ / / / __ \/ /
  / /_/ / /_/ / / / / /
 / _, _/ __  / /_/ / /___
/_/ |_/_/ /_/_____/_____/

  Ruby Hardware Description Language
```

# RHDL

RHDL is a Ruby DSL for designing and simulating digital hardware. Run a
component directly in Ruby, or compile its hierarchy to verified CIRCT MLIR.
The compiled design drives Verilog export, native simulation, gate-level
synthesis and schematics. RHDL can also import HDL and raise it into Ruby
components.

The [CIRCT workspace](packages/circt-workspace/README.md) organizes the compiler,
runtime, language SDKs, examples and applications into separate projects
in this repository. See the [Ruby SDK](packages/circt-rb/README.md) for
the individual gems and the [developer guide](packages/circt-docs/README.md)
for the end-to-end flow and plugin interfaces.

Demo: [Web Simulator](https://skryl.github.io/rhdl)

![Web Simulator](docs/screenshots/karateka.gif)

## Features

- **Component DSLs**: Ruby-based DSLs for combinational, sequential, memory, and state machine components
- **Verilog Export**: Generate synthesizable Verilog from Ruby definitions
- **HDL Simulation**: RTL-level and Gate-level simulation using a fast Rust backend
- **Component Library**: Gates, flip-flops, registers, ALU, memory, CPU examples, and more
- **Gate-Level Synthesis**: Lower components to primitive gate netlists (AND, OR, XOR, NOT, MUX, DFF)
- **Diagram Generation**: Multi-level circuit diagrams with SVG, PNG, and DOT output
- **Web Simulator**: WASM based simulator for running your designs in the browser

## Documentation

| Document | Description |
|----------|-------------|
| [Overview](docs/overview.md) | Introduction to the HDL framework |
| [CLI Reference](docs/cli.md) | Command line interface reference |
| [DSL Guide](docs/dsl.md) | Synthesizable components, [clocked cases and priority selection](docs/dsl.md#clocked-cases-and-priority-selection) |
| [Components](docs/components.md) | Complete reference for all HDL components |
| [Simulation](docs/simulation.md) | Core simulation engine infrastructure |
| [CIRCT migration](docs/circt.md) | Toolchain, changed APIs and compiled designs |
| [Export](docs/export.md) | Verilog and gate-level export |
| [Gate-Level Backend](docs/gate_level_backend.md) | Gate-level synthesis and simulation |
| [Diagrams](docs/diagrams.md) | Multi-level circuit diagrams |
| [Debugging](docs/debugging.md) | Signal probing, breakpoints, and TUI |
| [8-bit CPU](docs/8bit_cpu.md) | Sample 8-bit CPU reference |
| [MOS 6502](docs/mos6502_cpu.md) | MOS 6502 CPU implementation |
| [Apple II](docs/apple2.md) | Apple II emulation |
| [Game Boy](docs/gameboy.md) | DMG gameplay, hardware models and import workflow |
| [RISC-V + Linux/xv6](docs/riscv.md) | RISC-V RV32I CPU implementation with Linux and xv6 build/boot workflows |
| [Web Simulator](docs/web_simulator.md) | Browser simulator, VCD tracing, Apple II, Game Boy and RISC-V |

## Web Simulator

The [browser simulator](docs/web_simulator.md#simulation-workers) runs
the hardware clock in a Web Worker while the page handles controls and
display updates. Switching tabs pauses rendering in the hidden panel.
The debugger supports breakpoints, memory inspection,
VCD export and source exploration. Open **Components** for live signal
values or **Schematic** for the [interactive circuit diagram](docs/web_simulator.md#schematic-renderer).

- [Open the simulator](https://skryl.github.io/rhdl/) with the default Apple II preset.
- [Play Prince of Persia](https://skryl.github.io/rhdl/?runner=gameboy) on the handwritten Game Boy.
- [Inspect signals or save a VCD](docs/web_simulator.md#panel-visibility-and-tracing), including sampled board pins on Arcilator and Verilator.
- [Build and test the simulator](docs/web_simulator.md) from a checkout.

## Quick Start

### Run a component in a Ruby shell

From the checkout, start IRB with the Ruby interpreter. This path needs
no project gems, native extensions or compiler.

```sh
RHDL_MINIMAL_RUNTIME=1 irb -Ilib -rrhdl
```

```ruby
class Inverter < RHDL::Sim::Component
  input :a
  output :y
  behavior { y <= ~a }
end

dut = Inverter.new('inv')
dut.set_input(:a, 0)
dut.propagate
dut.get_output(:y) # => 1
dut.set_input(:a, 1)
dut.propagate
dut.get_output(:y) # => 0
```

For a script, use `RHDL_MINIMAL_RUNTIME=1 ruby --disable-gems -Ilib -rrhdl example.rb`.
The [reference tests](docs/circt.md#ruby-reference-and-backend-parity)
replay the same inputs on this interpreter and the compiled backends.

### Installation

The Ruby SDK requires Ruby 3.1 or later. CI uses Ruby 3.3. Use the checkout
Gemfile for the local `circt` prerelease and its supporting gems. The
published verifier preview provides a smaller API. Keep using `require 'rhdl'`
in existing checkout scripts. The `rhdl` gem on RubyGems is unrelated.

```bash
gem install bundler -v '~> 2.5'
bundle install
bundle exec circt --help
bundle exec rhdl --help
```

Compiling a new design for
Verilog, native simulation, schematics or gate-level synthesis requires CIRCT
`firtool-1.143.0`. Install the pinned tools before compiling. To run
the native backends, also install stable Rust and build the extensions.

```bash
bundle exec rake deps:circt
export PATH="$HOME/.local/bin:$PATH"
# On Linux, if the loader cannot find the CIRCT libraries
export LD_LIBRARY_PATH="$HOME/.local/lib:$LD_LIBRARY_PATH"
bundle exec rake native:build native:check
```

A saved model runs with its matching backend without loading CIRCT.
See the [architecture diagram](docs/overview.md#architecture) and the
[CIRCT migration guide](docs/circt.md) for examples,
including how to move from the earlier Ruby IR APIs. Run `rhdl` commands
below as `bundle exec rhdl` from the checkout.

### Defining Components with the DSL

These components use the combinational, sequential, memory and state machine DSLs.

#### Combinational Logic

```ruby
require 'rhdl'

class SimpleALU < RHDL::Sim::Component
  input :a, width: 8
  input :b, width: 8
  input :op, width: 2
  output :result, width: 8

  behavior do
    result <= case_select(op, {
      0 => a + b,
      1 => a - b,
      2 => a & b,
      3 => a | b
    }, default: 0)
  end
end
```

#### Sequential Logic

```ruby
require 'rhdl'

class Counter < RHDL::Sim::SequentialComponent
  include RHDL::DSL::Sequential

  input :clk
  input :rst
  input :en
  output :count, width: 8

  sequential clock: :clk, reset: :rst, reset_values: { count: 0 } do
    count <= mux(en, count + 1, count)
  end
end
```

#### Memory Components

```ruby
require 'rhdl'

class RAM256x8 < RHDL::Sim::Component
  include RHDL::DSL::Memory

  input :clk
  input :we
  input :addr, width: 8
  input :din, width: 8
  output :dout, width: 8

  memory :mem, depth: 256, width: 8
  sync_write :mem, clock: :clk, enable: :we, addr: :addr, data: :din
  async_read :dout, from: :mem, addr: :addr
end
```

#### State Machines

```ruby
require 'rhdl'

class TrafficLight < RHDL::Sim::SequentialComponent
  include RHDL::DSL::StateMachine

  input :clk
  input :rst
  input :sensor
  output :red
  output :yellow
  output :green

  state_machine clock: :clk, reset: :rst do
    state :RED, value: 0 do
      output red: 1, yellow: 0, green: 0
      transition to: :GREEN, when_cond: :sensor
    end

    state :YELLOW, value: 1 do
      output red: 0, yellow: 1, green: 0
      transition to: :RED, after: 3
    end

    state :GREEN, value: 2 do
      output red: 0, yellow: 0, green: 1
      transition to: :YELLOW, when_cond: proc { in_val(:sensor) == 0 }
    end

    initial_state :RED
  end
end
```

#### Hierarchical Components

Connect an ALU to a register using `instance`, `wire` and `port`.

```ruby
require 'rhdl'

class MyDatapath < RHDL::Sim::Component
  input :clk
  input :rst
  input :a, width: 8
  input :b, width: 8
  input :op, width: 4
  input :en
  output :result, width: 8

  # Internal wire
  wire :alu_out, width: 8

  # Sub-component instances
  instance :alu, RHDL::HDL::ALU, width: 8
  instance :reg, RHDL::HDL::Register, width: 8

  # Port connections
  port :a => [:alu, :a]
  port :b => [:alu, :b]
  port :op => [:alu, :op]
  port :en => [:reg, :en]
  port [:alu, :result] => :alu_out
  port :alu_out => [:reg, :d]
  port :clk => [:reg, :clk]
  port :rst => [:reg, :rst]
  port [:reg, :q] => :result
end
```

### Exporting to Verilog

Compile a library component once. Save the complete MLIR hierarchy, a native
interpreter model and the Verilog generated by `firtool`.

```ruby
require 'rhdl'
require 'rhdl/sim/session'

design = RHDL::HDL::FullAdder.to_circt_design(top_name: 'adder')
File.write('adder.mlir', design.mlir)
model = RHDL::Sim::Backends.default.build(design, backend: :interpreter, cache: 'build')
File.write('adder.path', File.dirname(model.path))
RHDL::Codegen.write_verilog(design, path: 'adder.v')
```

For a design with children, `design.mlir` and `MyDatapath.to_mlir_hierarchy`
include all referenced modules. `MyDatapath.to_ir` returns the top module's
MLIR text. See [Export](docs/export.md) for the CLI and Ruby APIs.

### Simulation

Use the Ruby reference simulator to check a component without compiling it.

```ruby
require 'rhdl'

# Create an ALU
alu = RHDL::HDL::ALU.new("my_alu", width: 8)
alu.set_input(:a, 10)
alu.set_input(:b, 5)
alu.set_input(:op, RHDL::HDL::ALU::OP_ADD)
alu.propagate

puts alu.get_output(:result)  # => 15
```

## Examples

The example systems include handwritten components and designs imported from HDL.

| Example | Type | CPU | Description |
|---------|------|-----|-------------|
| [MOS 6502](docs/mos6502_cpu.md) | Processor | 8-bit | Classic 1970s microprocessor |
| [Apple II](docs/apple2.md) | Computer | 6502 | Complete 1977 personal computer |
| [Game Boy](docs/gameboy.md) | Console | SM83 | DMG gameplay on handwritten and imported designs |
| [RISC-V](docs/riscv.md) | Processor | 32-bit | RV32I cores with xv6 readiness and UART/virtio validation |
| [SPARC64](examples/sparc64/README.md) | Processor | 64-bit | W1 and T1 import and multicore verification |
| [AO486](docs/cli.md#examples-ao486-command) | Processor | x86 | CIRCT import, CPU parity and DOS runner |

### MOS 6502 CPU

Complete behavior simulation of the MOS 6502 with all 56 instructions, 13 addressing modes, and BCD arithmetic.

```
+----------------------------------------------------------+
|                      MOS6502::CPU                        |
+----------------------------------------------------------+
|  +----------------------------------------------------+  |
|  |                     Datapath                       |  |
|  |  +-------+  +-------+  +-------+  +-------------+  |  |
|  |  | A(8b) |  | X(8b) |  | Y(8b) |  | Status(8b)  |  |  |
|  |  +-------+  +-------+  +-------+  | N V B D I Z C  |  |
|  |  +--------+  +-------+           +-------------+   |  |
|  |  | PC(16b)|  | SP(8b)|                             |  |
|  |  +--------+  +-------+                             |  |
|  |  +-------------------------------------------------+  |
|  |  |              ALU (14 operations)                |  |
|  |  +-------------------------------------------------+  |
|  +----------------------------------------------------+  |
|  +----------------------------------------------------+  |
|  |         Control Unit (26-state FSM)                |  |
|  +----------------------------------------------------+  |
|  +----------------------------------------------------+  |
|  |      Instruction Decoder (151 opcodes)             |  |
|  +----------------------------------------------------+  |
+----------------------------------------------------------+
```

**CLI Options:**
```bash
rhdl examples mos6502 --demo           # Run demo program
rhdl examples mos6502 --karateka       # Play Karateka game
```

**Quick Example:**
```ruby
require 'rhdl'
require_relative 'examples/mos6502/hdl/harness'

cpu = RHDL::Examples::MOS6502::Harness.new
cpu.assemble_and_load(<<~'ASM', 0x8000)
  LDA #$42
  STA $00
  BRK
ASM
cpu.run(2)
puts cpu.read_mem(0)  # => 66
```

### Apple II

Complete Apple II emulation with video modes, keyboard, speaker, and Disk II controller.

```
+-----------------------------------------------------------------------+
|                           Apple II System                             |
+-----------------------------------------------------------------------+
|  +-----------+     +----------+     +--------------------------+      |
|  |  MOS 6502 |     |  Timing  |     |     Video Generator      |      |
|  |    CPU    |<--->|Generator |---->|  - Text (40x24)          |      |
|  |   1 MHz   |     |  14 MHz  |     |  - Lo-res (40x48)        |      |
|  +-----------+     +----------+     |  - Hi-res (280x192)      |      |
|        |                            +--------------------------+      |
|  +-----+--------------------------------------------------+           |
|  |                   Address/Data Bus                     |           |
|  +--+--------+--------+--------+--------+---------+-------+           |
|     |        |        |        |        |         |                   |
|  +--+--+  +--+--+  +--+--+  +--+--+  +--+---+  +--+--+                |
|  | 48KB|  | 12KB|  | I/O |  |Disk |  |Key-  |  |Speak|                |
|  | RAM |  | ROM |  | Page|  | II  |  |board |  | er  |                |
|  +-----+  +-----+  +-----+  +-----+  +------+  +-----+                |
+-----------------------------------------------------------------------+
```

**CLI Options:**
```bash
rhdl examples apple2 --appleiigo              # Run with AppleIIGo ROM
rhdl examples apple2 --karateka --hires       # Play Karateka in hi-res
rhdl examples apple2 --appleiigo --disk g.dsk # Load disk image
rhdl examples apple2 --demo                   # Run demo program
```

### Game Boy

The CLI defaults to the handwritten RHDL model in `examples/gameboy/hdl/`.
For comparison with MiSTer, generate the [imported model](docs/gameboy.md#importing-the-reference-design)
and select it with `--source examples/gameboy/import`. The
[runtime parity checks](docs/gameboy.md#runtime-parity) compare backends.
The [Prince of Persia test](docs/gameboy.md#prince-of-persia-gameplay) plays
through the start of Level 1 with scripted controller input.

To use the [Game Boy web runner](docs/web_simulator.md#game-boy-runner) locally, run
`bundle exec rake web:check web:start` and open
[Game Boy on localhost](http://localhost:8080/?runner=gameboy).
The handwritten board runs Prince of Persia on Verilator by default.
A Web Worker clocks the live circuit while the browser handles controls
and presents each completed LCD frame. The clock targets the original
DMG cadence of about 59.73 Hz. Playback slows if the browser cannot
present each frame in time.
**Scheduled Verilator** optimizes DMG clock batches. Uncheck it to switch
to ordinary Verilator evaluation while keeping the same game state.
Use the on-screen pad or the arrow keys, **Z** and **X** for A and B,
**Enter** for Start and **Shift** for Select. Hold **Right** at the New
game menu, choose **Level 1** to start in the dungeon or choose **DMG boot**
to run the firmware from reset.

```
+-----------------------------------------------------------------------+
|                          Game Boy System                              |
+-----------------------------------------------------------------------+
|  +---------+    +-------+    +---------------------------+            |
|  |  SM83   |    | Timer |    |      PPU (Video)          |            |
|  |  CPU    |<-->|Counter|--->|  - Background layer       |            |
|  | 4.19MHz |    +-------+    |  - Window layer           |            |
|  +----+----+                 |  - 40 sprites (8x8/8x16)  |            |
|       |                      |  - 160x144 LCD            |            |
|  +----+--------------------------------------------------+            |
|  |                  Address/Data Bus                     |            |
|  +--+------+------+------+------+------+------+----------+            |
|     |      |      |      |      |      |      |                       |
|  +--+-+  +-+-+  +-+-+  +-+-+  +-+-+  +-+-+  +-+----+                  |
|  |ROM |  |VRAM| |WRAM| |OAM | |HRAM| |I/O|  | APU  |                  |
|  |0-8M|  |8KB | |8KB | |160B| |127B| |   |  | 4ch  |                  |
|  +----+  +---+  +----+ +----+ +----+ +---+  +------+                  |
+-----------------------------------------------------------------------+
```

**CLI Options:**
```bash
rhdl examples gameboy examples/gameboy/software/roms/cpu_instrs.gb  # Run test ROM
rhdl examples gameboy --demo                   # Enable the LCD and idle
rhdl examples gameboy --pop                    # Load Prince of Persia ROM
rhdl examples gameboy --audio --pop            # Enable audio
rhdl examples gameboy import --out examples/gameboy/import # Regenerate examples/gameboy/import from the reference HDL
rhdl examples gameboy --mode verilog --source examples/gameboy/import --top Gameboy --use-rhdl-source --pop
rhdl examples gameboy --mode circt --source examples/gameboy/import --use-normalized-source --pop
```

### RISC-V RV32I

Modern 32-bit RISC-V processor with single-cycle and 5-stage pipelined implementations.

**Single-Cycle Datapath:**
```
+-----------------------------------------------------------------------+
|                    RV32I Single-Cycle Datapath                        |
+-----------------------------------------------------------------------+
|  +------+    +------+    +-------+    +-------+                       |
|  |  PC  |--->| Inst |--->|Decoder|--->|Control|                       |
|  | Reg  |    | Mem  |    |       |    |Signals|                       |
|  +--+---+    +------+    +-------+    +---+---+                       |
|     |                                     |                           |
|  +--+-------------------------------------+--+                        |
|  |              Datapath Muxes               |                        |
|  +--+--------+-------------------+-----------+                        |
|     |        |                   |                                    |
|  +--+--+  +--+--+            +---+--+    +------+                     |
|  | PC  |  | Reg |  rs1/rs2   | ALU  |--->| Data |                     |
|  |+4/Br|  |File |----------->|      |    | Mem  |                     |
|  +-----+  |32x32|            +------+    +------+                     |
|           +--+--+                |           |                        |
|              ^                   v           v                        |
|              +--------[ Write Back ]<--------+                        |
+-----------------------------------------------------------------------+
```

**5-Stage Pipeline:**
```
+------+    +------+    +------+    +------+    +------+
|  IF  |--->|  ID  |--->|  EX  |--->| MEM  |--->|  WB  |
+------+    +------+    +------+    +------+    +------+
 Fetch      Decode      Execute     Memory     Write
 Inst       Regs/Imm    ALU/Br      Access     Back
```

**Usage:**
```ruby
require 'rhdl'
require_relative 'examples/riscv/hdl/ir_harness'

harness = RHDL::Examples::RISCV::IRHarness.new(backend: :jit)
harness.load_program([
  0x00500093,  # addi x1, x0, 5
  0x00A00113,  # addi x2, x0, 10
  0x002081B3,  # add x3, x1, x2
])
harness.reset!
harness.run_cycles(10)
puts "x3 = #{harness.read_reg(3)}"  # => 15
```

**CLI Options:**
```bash
# Run a RISC-V binary in the terminal runner
# Defaults: --mode ir --sim compile
rhdl examples riscv path/to/program.bin

# Choose mode/backend and display mode
rhdl examples riscv --mode ir --sim compile --io mmap path/to/program.bin

# Core selection (default is single)
rhdl examples riscv --core pipeline path/to/program.bin
rhdl examples riscv --core single path/to/program.bin

# Show live debug panel (ESC toggles command mode)
rhdl examples riscv -d --io uart path/to/program.bin

# Launch xv6 (forces UART mode automatically)
git submodule update --init --recursive examples/riscv/software/xv6
./examples/riscv/software/build_xv6.sh
rhdl examples riscv --xv6 -d
rhdl examples riscv --xv6 --mode verilog
rhdl examples riscv --xv6 --mode circt

# Build Linux kernel artifacts (Phase 0 source workflow)
git submodule update --init --recursive examples/riscv/software/linux
./examples/riscv/software/build_linux.sh
# Buildroot for prebuilt toolchain defaults to linux/amd64 Buildroot host images.

# Run Linux via the top-level CLI (forces UART mode automatically)
rhdl examples riscv --linux
rhdl examples riscv --linux --mode verilog
rhdl examples riscv --linux --mode circt

# Optional Linux artifact overrides (initramfs + custom DTB)
rhdl examples riscv --linux \
  --initramfs path/to/initramfs.cpio \
  --dtb path/to/riscv.dtb

# Headless run for CI/smoke tests
rhdl examples riscv --headless --cycles 200000 path/to/program.bin
```

Linux milestones are covered in `spec/examples/riscv/linux_boot_milestones_spec.rb`.
Additional Linux compatibility specs live under `spec/examples/riscv/linux_*_spec.rb`.
xv6 shell I/O coverage across IR/Verilator/Arcilator lives in `spec/examples/riscv/xv6_shell_io_spec.rb`.

See each example's documentation for complete details on architecture, instruction sets, and CLI options.

## Project Structure

```
rhdl/
├── lib/rhdl/
│   ├── dsl/              # Ruby component definitions and elaboration
│   ├── codegen/circt/    # CIRCT designs, verification and import
│   ├── codegen/netlist/  # Gate-level lowering
│   ├── sim/              # Ruby simulator and native backends
│   ├── hdl/              # Component library
│   ├── cli/              # Commands and build tasks
│   ├── debug/            # Signal probing and debugging
│   ├── tui/              # Terminal interface
│   └── diagram/          # Diagram rendering
├── examples/             # Systems, import workflows and runners
├── spec/                 # Component, backend and integration tests
├── web/                  # Browser simulator and checked-in WASM
└── docs/                 # Guides and API reference
```

## Command Line Interface

RHDL provides a comprehensive CLI for common operations. See [CLI Reference](docs/cli.md) for complete documentation.

```bash
# Interactive TUI debugger
rhdl tui sequential/counter              # Debug a counter component
rhdl tui RHDL::HDL::ALU --signals inputs # Debug ALU, show only inputs
rhdl tui --list                          # List available components

# Diagram generation
rhdl diagram --all                       # Generate all diagrams
rhdl diagram RHDL::HDL::ALU --format svg # Single component diagram

# Verilog export
rhdl export --all                        # Export all components
rhdl export --lang verilog --out ./out RHDL::HDL::Counter
rhdl export --lang verilog --tool firtool --out ./out RHDL::HDL::Counter  # uses the pinned firtool release

# CIRCT import/raise
rhdl import --mode verilog --input ./cpu.v --out ./generated   # requires circt-verilog
rhdl import --mode mixed --manifest ./import.yml --out ./generated # requires ghdl + circt-verilog
rhdl import --mode mixed --input ./rtl/top.sv --top top --out ./generated # mixed autoscan fallback when manifest omitted
rhdl import --mode circt --input ./cpu.mlir --out ./generated
rhdl import --mode circt --input ./soc.mlir --out ./generated --top soc_top --extern pll --report ./generated/import_report.json

# Gate-level synthesis
rhdl gates --export                      # Export to JSON netlists
rhdl gates --stats                       # Show synthesis statistics

# Example emulators
rhdl examples apple2 --demo              # Run Apple II demo mode
rhdl examples gameboy --demo             # Run Game Boy demo mode
rhdl examples gameboy import --out examples/gameboy/import             # Regenerate Game Boy imported HDL tree
rhdl examples riscv --xv6 -d             # Run RISC-V xv6 with debug panel
```

## Execution Backends

### Behavioral Simulation (Ruby)

Use `set_input`, `propagate` and `get_output` as in the
[simulation example](#simulation). This path runs the Ruby component directly.

### IR-Level Simulation (Word-Level)

Reopen the model saved in [Exporting to Verilog](#exporting-to-verilog).
The path file identifies a directory containing the executable plan and
its manifest. Running it needs the matching native extension. Compiling
a new design requires [CIRCT](docs/circt.md#install-the-compiler).

```ruby
require 'rhdl/sim/session'

model = RHDL::Sim::Model.load(File.read('adder.path'))
RHDL::Sim::Session.open(model) do |sim|
  sim.poke('a', 1).poke('b', 1).poke('cin', 0).evaluate
  sim.expect('sum', 0).expect('cout', 1)
end
```

### Gate-Level (Netlist) Simulation

Lower the same adder to primitive gates. Netlist ports include the top
module name, and each lane represents an independent test vector.

```ruby
require 'rhdl'

design = RHDL::HDL::FullAdder.to_circt_design(top_name: 'adder')
sim = RHDL::Sim.gate_level(design, backend: :interpreter, lanes: 1)
begin
  sim.poke('adder.a', 1)
  sim.poke('adder.b', 1)
  sim.poke('adder.cin', 0)
  sim.evaluate
  p [sim.peek('adder.sum'), sim.peek('adder.cout')]  # => [0, 1]
ensure
  sim.close
end
```

Both native simulators support `:interpreter`, `:jit` and `:compiler`. Build
the selected backend before running it. See [Simulation](docs/simulation.md)
and the [gate-level guide](docs/gate_level_backend.md).

### Verilog Export & External Simulation

Check the exported Verilog with Icarus Verilog or Verilator.

```bash
iverilog -g2012 -tnull adder.v
verilator --lint-only adder.v
```

The [CLI reference](docs/cli.md) lists examples with Verilator (`--mode verilog`)
and Arcilator (`--mode circt`) runners.

## Performance Benchmarks

RHDL includes benchmarking tasks to measure simulation performance across backends.
The [Game Boy web benchmark](docs/performance.md#game-boy-in-chromium) requires
the web dependencies and Playwright Chromium.

```bash
rake bench:native[gates]             # Benchmark gate-level simulation
rake bench:native[cpu8bit,cycles]    # Benchmark 8-bit CPU FastHarness (compiler vs arcilator_gpu)
rake bench:native[mos6502,cycles]    # Benchmark MOS 6502 CPU
rake bench:native[apple2,cycles]     # Benchmark Apple II full system
rake bench:native[gameboy,frames]    # Benchmark GameBoy with Prince of Persia
rake bench:web[apple2,cycles] # Benchmark Apple II web WASM backends
rake bench:web[riscv,cycles]  # Benchmark RISC-V web WASM backends
rake 'bench:web[gameboy,3]'  # Compare Level 1 in Chromium, three samples per backend
```

**Sample Results (1M cycles):**

| System | JIT | Compiler | Verilator | Compiler Speedup |
|--------|-----|----------|-----------|------------------|
| MOS 6502 | 0.23M/s | 1.58M/s | ~5.6M/s | 6.8x vs JIT |
| Apple II | 0.06M/s | 0.28M/s | ~5.6M/s | 4.8x vs JIT |
| GameBoy | - | 1.27 MHz | ~5.8 MHz | 30% real-time |

**Backend Selection Guide:**
- **< 100K cycles**: Use JIT (fast startup)
- **100K - 1M cycles**: Use JIT or Compiler
- **> 1M cycles**: Use Compiler, Verilator, or CIRCT/MLIR (Arcilator)
- **Maximum RTL speed**: Use Verilator or CIRCT/MLIR (requires external tools)

See [Performance Guide](docs/performance.md) for detailed benchmarks and optimization tips.

## Rake Tasks

Use `bundle exec rake packages:check` to build and load the 25 development
gems in isolation. Add `packages:contracts` for the serialized compiler
interfaces, or run `packages:native` for installed native execution.

Start with a single test or the smallest [test level](docs/circt.md#test-levels)
that covers the change. Bare `rake`, `rake spec` and `rake pspec` run the
short suite. Each larger level includes the smaller ones.

| Level | Ruby | Browser, from `web/` |
| --- | --- | --- |
| Short | `bundle exec rake spec:short` for fast checks | `bun run test:short` for unit tests |
| Med | `bundle exec rake pspec:med` for routine integration | `bun run test:med` for units and ordinary Chromium flows |
| Full | `bundle exec rake pspec:full` for all hardware checks including slow opt-ins | `bun run test:full` for all tests including xv6 boots and the Ruby terminal |

Use `spec` for one process or `pspec` for parallel workers. See the
[verification guide](docs/circt.md#verify-the-transition) and
[browser prerequisites](docs/web_simulator.md#run-tests) before running
the longer checks.

```bash
# Scope the test level to the affected code
bundle exec rspec spec/rhdl/cli/rakefile_interface_spec.rb
bundle exec rake 'spec:short[gameboy]'
bundle exec rake 'pspec:med[riscv]'
bundle exec rake 'pspec:full[ao486]'   # Includes long builds and boots

# Test and simulation benchmarks
bundle exec rake spec:bench[riscv,20]  # Benchmark 20 RISC-V spec files
bundle exec rake spec:bench[ao486,20] # Benchmark 20 AO486 spec files
bundle exec rake spec:bench[gameboy,20] # Benchmark 20 Game Boy spec files
bundle exec rake bench:native[ir,5000000]      # Benchmark IR runners
bundle exec rake bench:native[gates]           # Benchmark gate-level simulation
bundle exec rake bench:native[cpu8bit,5000000] # Benchmark 8-bit CPU compiler vs arcilator_gpu
bundle exec rake bench:web[apple2]     # Benchmark Apple II web compiler vs arcilator vs verilator
bundle exec rake bench:web[riscv]      # Benchmark RISC-V web compiler vs arcilator vs verilator
bundle exec rake 'bench:web[gameboy]' # Compare Game Boy circuit and UI frame rates in Chromium

# Dependency checks
bundle exec rake deps:install           # Install missing tools, including CIRCT firtool-1.143.0 and its LLVM tools
bundle exec rake deps:check             # General dependency status
bundle exec rake deps:check_gpu         # Fail-fast ArcToGPU toolchain check
RHDL_ENABLE_ARCILATOR_GPU=1 bundle exec rspec spec/examples/8bit/hdl/cpu/arcilator_gpu_parity_spec.rb # Require actual ArcToGPU parity on a supported host

# Native backends
bundle exec rake native:build          # Build native extensions
bundle exec rake native:check          # Check extension availability

# AO486 import/parity workflow (CLI)
git submodule update --init --recursive examples/ao486/reference
bundle exec exe/rhdl examples ao486 --bios --dos --headless # Print the first stable DOS prompt and continue until Ctrl+C
bundle exec exe/rhdl examples ao486 -m verilog --bios --dos --headless --cycles 100000 # Run AO486 on the Verilator-backed path using the shared mode naming
bundle exec exe/rhdl examples ao486 -m circt --bios --dos -d -s 5000 # Run AO486 on the Arcilator-backed path with boxed debug output
bundle exec exe/rhdl examples ao486 -m verilog --bios --dos-disk1 examples/ao486/software/bin/msdos622_boot.img --headless --cycles 100000 # Run the patched verbose MS-DOS 6.22 boot disk explicitly
bundle exec exe/rhdl examples ao486 import --out examples/ao486/import # Import rtl/ao486/ao486.v via CIRCT and regenerate examples/ao486/import
bundle exec exe/rhdl examples ao486 import --out examples/ao486/import --strategy stubbed # Force a stubbed CPU-top baseline import
bundle exec exe/rhdl examples ao486 import --out examples/ao486/import --report tmp/ao486_import_report.json # Emit AO486 import report JSON for the default CPU-top tree import
bundle exec exe/rhdl examples ao486 import --out examples/ao486/import --no-keep-structure # Keep flat output layout
bundle exec exe/rhdl examples ao486 import --out examples/ao486/import --strict # Require the AO486 strict gate to pass
bundle exec exe/rhdl examples ao486 parity # Run bounded Verilog (Verilator) vs raised RHDL (IR) parity harness
bundle exec exe/rhdl examples ao486 verify # Run AO486 importer + parity + import-path verification specs

# SPARC64 import workflow (CLI)
bundle exec exe/rhdl examples sparc64 import # Import the SPARC64 top-level baseline and regenerate examples/sparc64/import
bundle exec exe/rhdl examples sparc64 import --workspace tmp/sparc64_ws --keep-workspace # Keep staged import artifacts for debugging
bundle exec exe/rhdl examples sparc64 import --top sparc --top-file examples/sparc64/reference/T1-CPU/rtl/sparc.v # Import the core top instead of the default board-level W1 top

# Game Boy import workflow
bundle exec exe/rhdl examples gameboy import --out examples/gameboy/import # Import the Game Boy reference HDL and regenerate examples/gameboy/import
bundle exec exe/rhdl examples gameboy import --out examples/gameboy/import --auto-stub-modules # Import with simulation-safe stubs for wrapper-disabled subsystems
bundle exec ruby examples/gameboy/bin/gb import --out examples/gameboy/import --workspace tmp/gameboy_ws --keep-workspace --no-strict # Keep import artifacts for debugging and allow non-strict import

# Web simulator
bundle exec rake web:check             # Verify shipped simulator/design pairs and the production bundle
bundle exec rake web:build             # Generate web simulator WASM artifacts
bundle exec rake web:generate          # Generate web fixtures/artifacts
bundle exec rake web:bundle            # Bundle web app + runtime assets with Bun (web/dist/)
bundle exec rake web:start             # Start local web server with COOP/COEP headers

# Desktop app (Electrobun)
bundle exec rake desktop:install        # Install desktop dependencies (bun install in web/desktop)
bundle exec rake desktop:dev           # Build and launch desktop app in dev mode
bundle exec rake desktop:build         # Build desktop app package (development target)
bundle exec rake desktop:release       # Build desktop app package (stable target)
bundle exec rake desktop:clean         # Remove desktop build artifacts
```

## Component Library

| Category | Components |
|----------|------------|
| **Gates** | AND, OR, XOR, NOT, NAND, NOR, XNOR, Buffer, Tristate |
| **Flip-flops** | DFlipFlop, TFlipFlop, JKFlipFlop, SRFlipFlop, SRLatch |
| **Registers** | Register, ShiftRegister, Counter, ProgramCounter, StackPointer |
| **Arithmetic** | HalfAdder, FullAdder, RippleCarryAdder, Subtractor, Multiplier, Divider, ALU |
| **Combinational** | Mux2/4/8/N, Demux, Decoder, Encoder, BarrelShifter, ZeroDetect |
| **Memory** | RAM, DualPortRAM, ROM, RegisterFile, Stack, FIFO |

## License

MIT License
