# Game Boy Emulation

There are two RHDL models of the Game Boy. They share the runner interface
and have different hardware implementations.

| Source | How to use it | What it contains |
| --- | --- | --- |
| `examples/gameboy/hdl/` | Default source for the CLI and the board used in the browser | Handwritten RHDL with separate CPU, display, audio and memory components. Edit these files directly. |
| `examples/gameboy/import/` | [Import the reference design](#importing-the-reference-design) and select `--source examples/gameboy/import` | RHDL generated from MiSTer Verilog and VHDL through CIRCT, plus a board wrapper and build artifacts. Git ignores this directory. Regenerating the import replaces its contents. |

The [runtime parity tests](#runtime-parity) check the imported design
against MiSTer. Both implementations run the same LCD stripe program
and the [Prince of Persia regression](#prince-of-persia-gameplay).
These checks cover DMG boot, cartridge access, input and rendering on
the tested route through Level 1.

## Quick Start

### Play in the browser

[Open Prince of Persia](https://skryl.github.io/rhdl/?runner=gameboy)
or choose **Game Boy System Runner** and click **Load** in the web
simulator. The **I/O** tab shows the live 160 × 144 LCD of the handwritten
DMG board. The browser runs a precompiled WebAssembly model without a
local toolchain or MiSTer import.

The game starts at the **New game menu**. Hold **Right** to walk through
the door, or choose **Level 1** under **Start from** to start in the
first room. Hold **Down** to crouch. To see the opening sequence, choose
**Title** and press **Start** on each screen. **DMG boot** runs the
firmware from reset.

Use the [keyboard controls](#joypad-input) or press the on-screen
buttons with a mouse or touchscreen. **Pause** and **Resume** preserve
the current state. **Restart** returns to the selected starting point
and runs. The simulator's **Reset** returns there and pauses for stepping.

The browser clocks the circuit in a Web Worker during continuous play.
The display follows the original 59.73 Hz DMG refresh rate when the host
is fast enough. Slower hosts keep all hardware frames. Use the
[Chromium benchmark](performance.md#checking-live-game-boy-presentation)
to measure simulation throughput and actual LCD updates separately.

The Game Boy preset defaults to **Scheduled Verilator**. Turning the
checkbox off keeps the current board, cartridge and controls and switches
to Verilator’s ordinary evaluation loop. Both modes can start from cold
boot or the same saved states. The Rust **Compiler (AOT)**
and **Arcilator (CIRCT)** have their own checkpoints for the same three
scenes. The Rust **Interpreter** starts from DMG boot. See the
[web runner guide](web_simulator.md#game-boy-runner) for local setup,
cartridge limits and debugging, and the [browser tests](web_simulator.md#game-boy-tests-and-benchmark)
for repeatable checks.

### Running the Emulator

Run the commands below from the [workspace root](circt.md#set-up-the-workspace).
The CLI defaults to the native IR compiler on the handwritten model.
Follow the [compiler setup instructions](circt.md#install-the-compiler), including
`bundle exec rake native:build native:check`. This path needs no import.

The checkout includes one game, Prince of Persia (`pop.gb`), the CPU
diagnostic cartridge (`cpu_instrs.gb`) and a 256-byte DMG boot ROM
(`dmg_boot.bin`) under `examples/gameboy/software/roms/`.

```bash
# Load Prince of Persia on the handwritten model
bundle exec rhdl examples gameboy --pop

# Print the CPU state after 1,000 clocks, early in the boot ROM
bundle exec rhdl examples gameboy --pop --headless --cycles 1000

# Load the CPU diagnostics from a file
bundle exec rhdl examples gameboy examples/gameboy/software/roms/cpu_instrs.gb

# Generate a small test cartridge that enables the LCD and loops
bundle exec rhdl examples gameboy --demo

# Start the optional terminal audio backend
bundle exec rhdl examples gameboy --audio --pop
```

Simulation can be much slower than real time. The firmware scrolls the
logo before starting the game. The [gameplay test](#prince-of-persia-gameplay)
checks the title at 28,049,320 DMG dots after reset. Use the
[terminal controls](#joypad-input) to play or `Ctrl+C` to exit.

### Importing the Reference Design

Install the [HDL toolchain](circt.md#verify-the-transition) and initialize the
MiSTer submodule with `git submodule update --init --recursive -- examples/gameboy/reference`.
The importer requires `--out DIR` and cleans that directory by default.
Choose one import command below.

```bash
# Regenerate the canonical import tree
bundle exec rhdl examples gameboy import --out examples/gameboy/import

# Same import via the local bin wrapper
bundle exec ruby examples/gameboy/bin/gb import --out examples/gameboy/import

# Flatten the raised DSL instead of preserving the reference tree layout
bundle exec ruby examples/gameboy/bin/gb import --out examples/gameboy/import --no-keep-structure

# Keep the import workspace for debugging
bundle exec ruby examples/gameboy/bin/gb import --out examples/gameboy/import \
  --workspace tmp/gameboy_ws --keep-workspace

# Optionally stub the subsystems disabled by the wrapper
bundle exec ruby examples/gameboy/bin/gb import --out examples/gameboy/import --auto-stub-modules

# Allow the importer to write output/report artifacts without strict failure
bundle exec ruby examples/gameboy/bin/gb import --out examples/gameboy/import --no-strict
```

The import command reads the `gb` core and generates a `Gameboy` board
wrapper. It rebuilds `examples/gameboy/import`, writes `import_report.json`
there and preserves the original source directory layout by default.
Use `--no-keep-structure` for flat output.
`--auto-stub-modules` replaces `gb_savestates`, `gb_statemanager` and
`sprites_extra`. The parity suite uses the default import with no stubs.

After importing, choose a source for Verilator. The raised path loads the
generated Ruby components, compiles them through CIRCT and simulates the
resulting RTL. An ordinary 154-line frame with the display enabled takes
561,792 `clk_sys` cycles on the imported board.

```bash
# Imported RHDL, compiled and exported again
bundle exec rhdl examples gameboy --mode verilog --source examples/gameboy/import \
  --use-rhdl-source --pop

# Staged reference HDL, the default for Verilator on the import tree
bundle exec rhdl examples gameboy --mode verilog --source examples/gameboy/import \
  --top Gameboy --use-staged-source --pop

# Verilog emitted from the saved CIRCT core
bundle exec rhdl examples gameboy --mode verilog --source examples/gameboy/import \
  --use-normalized-source --pop
```

### Runtime parity

The importer stages the MiSTer design, including Verilog synthesized from
VHDL by GHDL. `circt-verilog` reads the staged HDL and emits the core MLIR.
RHDL verifies that core and raises it into Ruby components. Exporting those
components generates a second MLIR hierarchy that includes the board wrapper.

| Test source | Input to the runner | Backend |
| --- | --- | --- |
| Staged | `.mixed_import/pure_verilog_entry.v` and the board wrapper | Verilator or Arcilator |
| Normalized | `.mixed_import/gb.normalized.v` from firtool and the wrapper | Verilator |
| Raised | Verilog from fresh RHDL elaboration of `gameboy.rb` and its components | Verilator |
| Saved core | `.mixed_import/gb.core.mlir` bound to a generated board wrapper | Arcilator |
| Compiled IR | The flattened design compiled from the generated Ruby components | Native compiler |

The two opt-in boot tests compare 128 CPU samples from the first 16,384
clocks, then the final CPU state and LCD output at four million system
clocks. The Verilator test uses all three Verilog sources. For the
raised path, it copies only the Ruby hierarchy into a clean directory
and starts the runner with
`use_rhdl_source: true`. The second test compares staged and normalized
Verilator, staged and saved-core Arcilator, and compiled IR.

```bash
INCLUDE_SLOW_TESTS=1 RHDL_ENABLE_NON_VERILATOR_GAMEBOY_PARITY=1 \
  bundle exec rspec spec/examples/gameboy/import/runtime_parity_3way_verilator_spec.rb \
    spec/examples/gameboy/import/runtime_parity_3way_spec.rb
```

For a shorter check that reaches the cartridge, run the LCD tests.

```bash
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/gameboy/import/lcd_parity_spec.rb \
  spec/examples/gameboy/hdl/ppu/scanout_spec.rb
```

The [test firmware](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/gameboy/hdl/lcd_fixture.rb) sets up
alternating stripes, unmaps the boot ROM and loops on a cartridge instruction.
Each imported path runs 1,200,000 system clocks and checks the cartridge
byte during a read and the idle value between reads. The handwritten board
runs for two frames in the native compiler. Both tests compare all 160 pixels
on each of the 144 visible lines.

Use `bundle exec rhdl examples gameboy --help` for emulator options and
`bundle exec rhdl examples gameboy import --help` for importer options.

### Prince of Persia gameplay

Run the [gameplay regression](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/gameboy/import/gameplay_spec.rb)
from the workspace root with the same toolchain and submodule as the
import command.

```bash
INCLUDE_SLOW_TESTS=1 RHDL_IMPORT_PARITY_PROGRESS=1 \
  bundle exec rspec spec/examples/gameboy/import/gameplay_spec.rb
```

The test runs four Verilator builds and one native compilation. Append
`-e raised`, `-e staged`, `-e direct`, `-e handwritten` or `-e native` to run one
path. The default suite excludes these slow tests. Allow several hours
for all five. A selected gameplay test fails if its prerequisites are
missing or the ROM digests differ.

- **Direct** imports mixed HDL to a verified design with raising disabled.
  It checks the MLIR digest against the import report and runs the normalized
  Verilog exported from that design. The build produces no Ruby components.
- **Raised** imports MiSTer into Ruby, then starts with only the generated
  Ruby files. Before boot, it checks that the MLIR passed to the Verilog
  exporter matches a separate `to_mlir_hierarchy(fresh: true)` elaboration.
- **Staged** uses the reference HDL produced during a separate import.
- **Handwritten** exports the checked-in `hdl/` hierarchy with RHDL and
  firtool. This path needs no reference submodule or import step.
- **Native** runs the handwritten board on the CLI's default IR compiler.
  This tests the batched CPU, cartridge and LCD paths without Verilator.

All five start from reset with the same boot and cartridge ROMs. The
script applies ten button holds through the joypad and checks 17 screens.
The last check runs at 808,658,176 MiSTer system clocks, eight per DMG dot.
The handwritten wrapper advances one dot per step, so its inputs and
checkpoints use the same schedule divided by eight (101,082,272 dots).

The route uses Start to advance through the opening screens, walks
right to New Game, enters Level 1, crouches, runs through the gate,
drops to the lower passage, then pauses and resumes. The player runs right
and turns back over a loose tile to fall into the next room. Each checkpoint
samples during vertical blanking and compares the SHA-256 digest of 23,040
LCD shade indices, one byte per pixel in row order. The first mismatched
screen reports its name, system clock, frame count, scanline, CPU program
counter and digest. Use the same checkpoint on the other source to narrow
down the discrepancy.

The five paths share the same 17 expected screens. The expected picture for
the falling floor at clock 748,546,432 follows MiSTer at one pixel where
the independent PyBoy run differed. The next full picture agrees with
both. A separate comparison of 1,002 VBlanks found identical pixels on
the staged and raised designs. The handwritten board matched 999 of those
frames. The three differences occurred during palette changes between
scenes. See the [gameplay verification notes](https://github.com/skryl/rhdl/blob/codex/circt-reorg/prd/2026_12_26_gameboy_import_gameplay_prd.md#additional-vblank-comparisons)
for the measurements and limits of this comparison.

## Architecture

The following sections describe the DMG hardware and selected Game Boy
Color (CGB) extensions. The [HDL components](#hdl-components) section
identifies the interfaces in the handwritten model. Cartridge capacities
depend on the mapper and runner.

### System Block Diagram

```
+-----------------------------------------------------------------------------+
|                           Game Boy System                                    |
+-----------------------------------------------------------------------------+
|                                                                             |
|  +-----------+     +----------+     +---------------------------+           |
|  |   SM83    |     |  Timer   |     |      PPU (Video)          |           |
|  |   CPU     |<--->| Counter  |---->|  - Background layer       |           |
|  | 4.19 MHz  |     +----------+     |  - Window layer           |           |
|  +-----+-----+                      |  - 40 sprites (8x8/8x16)  |           |
|        |                            |  - 160x144 LCD output     |           |
|        v                            +---------------------------+           |
|  +-----+------------------------------------------------+                   |
|  |                     Address/Data Bus                 |                   |
|  +--+--------+--------+--------+--------+--------+------+                   |
|     |        |        |        |        |        |                          |
|  +--+--+  +--+--+  +--+--+  +--+--+  +--+--+  +--+--+                       |
|  | ROM |  | VRAM|  | WRAM|  | OAM |  | HRAM|  | I/O |                       |
|  |0-8MB|  | 8KB |  | 8KB |  |160B |  |127B |  |Regs |                       |
|  +-----+  +-----+  +-----+  +-----+  +-----+  +-----+                       |
|                                                                             |
|  +-----------+     +-----------+     +-----------+                          |
|  |    APU    |     |   Link    |     |  Joypad   |                          |
|  | 4 Channel |     |   Port    |     | 8 Buttons |                          |
|  +-----------+     +-----------+     +-----------+                          |
|                                                                             |
+-----------------------------------------------------------------------------+
```

### Memory Map

| Address Range | Size | Description |
|---------------|------|-------------|
| $0000-$00FF | 256B | Boot ROM (when enabled) |
| $0000-$3FFF | 16KB | Cartridge ROM, normally bank 0 after boot |
| $4000-$7FFF | 16KB | ROM Bank 1-N (switchable) |
| $8000-$9FFF | 8KB | Video RAM (VRAM) |
| $A000-$BFFF | 8KB | Cartridge RAM (if present) |
| $C000-$CFFF | 4KB | Work RAM Bank 0 |
| $D000-$DFFF | 4KB | Work RAM bank 1 on DMG, selectable banks 1–7 on CGB hardware |
| $E000-$FDFF | | Echo RAM (mirrors $C000-$DDFF) |
| $FE00-$FE9F | 160B | OAM (Object Attribute Memory) |
| $FEA0-$FEFF | | Unusable |
| $FF00-$FF7F | 128B | I/O Registers |
| $FF80-$FFFE | 127B | High RAM (HRAM) |
| $FFFF | 1B | Interrupt Enable Register |

### Interrupt Vectors

| Address | Description |
|---------|-------------|
| $0040 | V-Blank interrupt |
| $0048 | LCD STAT interrupt |
| $0050 | Timer interrupt |
| $0058 | Serial interrupt |
| $0060 | Joypad interrupt |

## CPU: SM83

The Game Boy CPU contains a Sharp SM83 core. Its registers and many
instructions resemble those of the Z80.

### Registers

```
+---+---+   +---+---+   +---+---+   +---+---+
| A | F |   | B | C |   | D | E |   | H | L |
+---+---+   +---+---+   +---+---+   +---+---+
   AF          BC          DE          HL

+-------+   +-------+
|  SP   |   |  PC   |
+-------+   +-------+
  Stack     Program
 Pointer    Counter
```

### Flags Register (F)

| Bit | Name | Description |
|-----|------|-------------|
| 7 | Z | Zero flag |
| 6 | N | Subtract flag |
| 5 | H | Half-carry flag |
| 4 | C | Carry flag |
| 3-0 | - | Always 0 |

### Instruction Set

The SM83 has 244 unprefixed instructions and 256 instructions selected
by the `$CB` prefix. Eleven base opcode bytes are undefined.

| Category | Instructions |
|----------|--------------|
| Load | LD, LDH, PUSH, POP |
| Arithmetic | ADD, ADC, SUB, SBC, INC, DEC, DAA, CPL |
| Logic | AND, OR, XOR, CP |
| Rotate/Shift | RLCA, RRCA, RLA, RRA, RLC, RRC, RL, RR, SLA, SRA, SRL, SWAP |
| Bit | BIT, SET, RES |
| Jump | JP, JR, CALL, RET, RETI, RST |
| Misc | NOP, HALT, STOP, DI, EI, SCF, CCF |

### Timing

| Clock | Frequency | Description |
|-------|-----------|-------------|
| Main | 4.194304 MHz | Master clock (DMG) |
| Main (GBC 2x) | 8.388608 MHz | Double-speed mode |
| M-cycle | ~1.05 MHz | Machine cycle (4 T-states) |
| Frame | ~59.7 Hz | Display refresh rate |

The [SM83 bus tests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/gameboy/hdl/cpu/sm83_bus_spec.rb)
check machine-cycle counts, memory transfers, conditional calls and
returns, interrupt entry, delayed EI, immediate DI and HALT behavior.
The handwritten CPU samples read data on T3. The
[board tests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/gameboy/hdl/gb_spec.rb) check the
resulting guest-visible LCD register reads and interrupt timing.

An independent comparison against PyBoy covered 498 ordinary and
CB-prefixed instructions across 48 starting states each. All 23,904
cases agreed on the resulting registers, flags, memory writes and
clock counts. That comparison excluded HALT, STOP, undefined opcodes,
interrupts and the timing of individual bus signals. The
[verification notes](https://github.com/skryl/rhdl/blob/codex/circt-reorg/prd/2026_12_26_gameboy_import_gameplay_prd.md#verification-notes)
describe the separate interrupt and decimal-adjust checks.

## PPU (Pixel Processing Unit)

### Video Modes

An ordinary frame contains 144 visible lines and ten lines of vertical
blanking, 456 dots per line and 70,224 dots in total. In DMG mode a
dot is one CPU T-state. The table gives the baseline timing for an
aligned background with no window or sprites.

| Mode | Baseline duration | Description |
|------|----------|-------------|
| 0 | 204 dots | H-Blank |
| 1 | 4,560 dots | V-Blank (10 lines) |
| 2 | 80 dots | OAM search |
| 3 | 172 dots | Drawing |

Fine scrolling, the window and sprite fetches can extend drawing and
shorten H-Blank. The first line after enabling the LCD skips OAM
search and lasts 453 dots. LY (`$FF44`) normally advances three dots
before the next line. It briefly reads 153 for six dots on DMG or
eight on CGB before reading zero while still in V-Blank.

The [video tests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/gameboy/hdl/ppu/video_pipeline_spec.rb)
exercise row timing, access to VRAM and OAM, sprite priority, window
positioning and palette writes during scanout. STAT interrupt sources
can change at different times from the mode bits. For example, the
OAM interrupt source rises two dots before mode 2 and the H-Blank
source rises one dot after mode 0 begins.

### Display Specifications

| Parameter | DMG | GBC |
|-----------|-----|-----|
| Resolution | 160x144 | 160x144 |
| Colors | 4 shades | 32,768 colors |
| BG Palettes | 1 | 8 |
| Sprite Palettes | 2 | 8 |
| Sprites | 40 total, 10/line | 40 total, 10/line |
| Sprite Size | 8x8 or 8x16 | 8x8 or 8x16 |
| Tile Size | 8x8 pixels | 8x8 pixels |
| BG Map | 32x32 tiles | 32x32 tiles |

### LCD Control Register ($FF40 - LCDC)

| Bit | Name | Description |
|-----|------|-------------|
| 7 | LCD Enable | 0=Off, 1=On |
| 6 | Window Tile Map | 0=$9800, 1=$9C00 |
| 5 | Window Enable | 0=Off, 1=On |
| 4 | BG/Window Tile Data | 0=$8800, 1=$8000 |
| 3 | BG Tile Map | 0=$9800, 1=$9C00 |
| 2 | Sprite Size | 0=8x8, 1=8x16 |
| 1 | Sprite Enable | 0=Off, 1=On |
| 0 | BG/Window Enable | 0=Off, 1=On (DMG) |

## APU (Audio Processing Unit)

The Game Boy APU produces sound through 4 channels:

### Channel 1: Square Wave with Sweep

```
+-------------+     +--------+     +--------+     +-----+
| Sweep Unit  |---->| Square |---->| Volume |---->| Mix |
| NR10        |     | Wave   |     | NR12   |     |     |
+-------------+     +--------+     +--------+     +-----+
                    | Duty   |
                    | NR11   |
                    +--------+
```

### Channel 2: Square Wave

```
+--------+     +--------+     +-----+
| Square |---->| Volume |---->| Mix |
| Wave   |     | NR22   |     |     |
| NR21   |     +--------+     +-----+
+--------+
```

### Channel 3: Programmable Wave

```
+--------+     +--------+     +-----+
| Wave   |---->| Volume |---->| Mix |
| RAM    |     | NR32   |     |     |
| $FF30+ |     +--------+     +-----+
+--------+
```

### Channel 4: Noise

```
+--------+     +--------+     +-----+
| LFSR   |---->| Volume |---->| Mix |
| NR43   |     | NR42   |     |     |
+--------+     +--------+     +-----+
```

### Audio Registers

| Register | Address | Description |
|----------|---------|-------------|
| NR10 | $FF10 | Channel 1 sweep |
| NR11 | $FF11 | Channel 1 duty/length |
| NR12 | $FF12 | Channel 1 volume envelope |
| NR13 | $FF13 | Channel 1 frequency low |
| NR14 | $FF14 | Channel 1 frequency high/control |
| NR21 | $FF16 | Channel 2 duty/length |
| NR22 | $FF17 | Channel 2 volume envelope |
| NR23 | $FF18 | Channel 2 frequency low |
| NR24 | $FF19 | Channel 2 frequency high/control |
| NR30 | $FF1A | Channel 3 enable |
| NR31 | $FF1B | Channel 3 length |
| NR32 | $FF1C | Channel 3 volume |
| NR33 | $FF1D | Channel 3 frequency low |
| NR34 | $FF1E | Channel 3 frequency high/control |
| NR41 | $FF20 | Channel 4 length |
| NR42 | $FF21 | Channel 4 volume envelope |
| NR43 | $FF22 | Channel 4 polynomial counter |
| NR44 | $FF23 | Channel 4 control |
| NR50 | $FF24 | Master volume |
| NR51 | $FF25 | Channel panning |
| NR52 | $FF26 | Sound enable |
| Wave RAM | $FF30–$FF3F | 32 four-bit samples for channel 3 |
| PCM12 | $FF76 | CGB digital levels of channels 1 and 2 |
| PCM34 | $FF77 | CGB digital levels of channels 3 and 4 |

The handwritten CPU accesses sound through the board bus. The Sound
component takes register offsets from `$FF10` and uses the `ce_2x`
enable. At 8,388,608 enables per second the frame sequencer advances
at 512 Hz. The regular tests cover the CPU bus, trigger delays, counters,
DAC release and signed mixing. With the MiSTer submodule and GHDL
installed, include the VHDL comparison to check register reads and both
stereo outputs with pop removal on and off. These tests observe the
hardware outputs directly. The terminal's `--audio` option starts a host
audio backend, but the runners do not stream the board's stereo samples
into it.

```bash
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/gameboy/hdl/apu
```

## Memory Bank Controllers (MBC)

The Game Boy uses memory bank controllers for cartridges larger than
32 KB. The HDL components under `hdl/mappers/` can be tested separately
from the board. The gameplay regression uses the runner's cartridge bus
and exercises MBC1 banking with `pop.gb`. Support for a standalone mapper
does not imply that the runner can play games that require it.

### MBC1

The [MBC1 component](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rb-examples/gems/circt-gameboy/lib/circt/examples/gameboy/hdl/mappers/mbc1.rb) uses
five bank bits from writes to `$2000–$3FFF` and two upper bits from
`$4000–$5FFF`. A low bank value of zero selects one. Writes to
`$6000–$7FFF` set the mode. Writing `$0A` in `$0000–$1FFF` enables RAM.
The cartridge size masks the available bank numbers.

| Mode | ROM at $0000–$3FFF | ROM at $4000–$7FFF | RAM at $A000–$BFFF |
| --- | --- | --- | --- |
| 0 | Bank 0 | Upper and low bank bits | Bank 0 |
| 1 | Upper bank bits shifted left five | Upper and low bank bits | Upper bank bits |

### MBC2

MBC2 has built-in 512×4-bit RAM.

| Feature | Specification |
|---------|---------------|
| ROM | Up to 256KB (16 banks) |
| RAM | 512x4 bits (built-in) |

### MBC3

MBC3 adds a real-time clock. The standalone component uses `ce_32k` for
clock ticks. The host supplies Unix time on the low 32 bits of `rtc_time`
and toggles bit 32 on each update. A write of `0` followed by `1` to
`$6000–$7FFF` latches a snapshot. The
[mapper tests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/gameboy/hdl/mappers/mbc3_spec.rb)
check reading the snapshot, halting the clock, day rollover and restoring
a backup with elapsed time.

| Feature | Specification |
|---------|---------------|
| ROM | Up to 2MB (128 banks) |
| RAM | Up to 32KB (4 banks) |
| RTC | Seconds, Minutes, Hours, Days |

### MBC5

MBC5 supports a nine-bit ROM bank number.

| Feature | Specification |
|---------|---------------|
| ROM | Up to 8MB (512 banks) |
| RAM | Up to 128KB (16 banks) |
| Rumble | Optional motor support |

## HDL Components

### Gameboy (`examples/gameboy/hdl/gameboy.rb`)

The handwritten simulation top combines the GB core with clock generation.
It accepts an eight-bit active-low `joystick` input and returns the selected
group through the core's `joy_din` pins. The runners supply cartridge and
firmware data on `cart_do` and `boot_rom_do`. With `speedup` asserted, the
handwritten model runs one DMG dot per system clock.

### GB (`examples/gameboy/hdl/gb.rb`)

The core connects the CPU, memory, video, sound, timer, serial link
and interrupt controller. Its principal signals are listed below.

| Signals | Function |
| --- | --- |
| `clk_sys`, `reset` | System clock and reset |
| `ce`, `ce_2x` | Normal and double-rate clock enables |
| `joy_p54`, `joy_din` | Two row select outputs and four active-low inputs for P1 |
| `lcd_data_gb`, `lcd_data` | Two-bit DMG shade index and 15-bit color value |
| `lcd_clkena` | Sample one pixel on **each** enabled rising edge of `clk_sys`, including consecutive valid cycles |
| `audio_l`, `audio_r` | 16-bit stereo output |

### SM83 (`examples/gameboy/hdl/cpu/sm83.rb`)

The CPU decodes instructions and tracks machine cycles and T-states.
It handles IME, HALT and STOP. The GB core owns IE, IF and interrupt
priority. Register and execution probes include the internal PC, distinct
from the address currently on the bus. See [CPU timing](#timing).

### Video (`examples/gameboy/hdl/ppu/video.rb`)

Video renders the background, window and sprites, handles OAM DMA and
generates LCD timing and interrupts. The [video mode timings](#video-modes)
include the special first line after LCD enable.

### Sound (`examples/gameboy/hdl/apu/sound.rb`)

Master audio processor coordinating all channels.

**Channels:**
- `channel_square.rb` - Square wave (x2)
- `channel_wave.rb` - Programmable wave
- `channel_noise.rb` - Noise generator

### Timer (`examples/gameboy/hdl/timer.rb`)

Timer and divider counter.

**Registers:**
- DIV ($FF04) - Divider (increments at 16384 Hz)
- TIMA ($FF05) - Timer counter
- TMA ($FF06) - Timer modulo
- TAC ($FF07) - Timer control

### Mappers (`examples/gameboy/hdl/mappers/`)

Memory bank controller implementations.

- `mbc1.rb` - MBC1 mapper
- `mbc2.rb` - MBC2 mapper
- `mbc3.rb` - MBC3 mapper with RTC
- `mbc5.rb` - MBC5 mapper with rumble

## Simulation Backends

The CLI defaults to `--mode ir --sim compile`. All three native IR
backends consume a flattened CIRCT design from the selected RHDL tree.
Replace `--pop` with a ROM path as the final argument to choose another
cartridge. Append `--headless --cycles 1000` for a bounded startup check.

```bash
# Handwritten RHDL
bundle exec rhdl examples gameboy --mode ir --sim interpret --pop
bundle exec rhdl examples gameboy --mode ir --sim jit --pop
bundle exec rhdl examples gameboy --mode ir --sim compile --pop
bundle exec rhdl examples gameboy --mode verilog --use-rhdl-source --pop

# After running the import command
bundle exec rhdl examples gameboy --mode ir --source examples/gameboy/import --pop
bundle exec rhdl examples gameboy --mode circt --source examples/gameboy/import --pop
```

Verilator (`--mode verilog`) and Arcilator (`--mode circt`) default to
staged Verilog, which requires an import tree. Choose at most one of
the following source flags.

| Flag | Source |
| --- | --- |
| `--use-staged-source` | Staged reference HDL in the import tree |
| `--use-normalized-source` | firtool output in the import tree |
| `--use-rhdl-source` | Fresh elaboration of the selected RHDL hierarchy. Use this flag for the handwritten model with Verilator. |

The separate `--mode ruby` runner initializes post-boot registers and
advances simplified counters without executing CPU instructions. It
does not run a game. When using the Ruby API, specify
`HeadlessRunner.new(mode: :ir)` to match the CLI's compiler default.
The no-argument constructor selects the simplified runner.

The programmatic Arcilator runner can also bind the cartridge and boot
ROM wrapper directly to the saved core. The wrapper and the original
imported modules are verified together before ARC lowering.

```ruby
require 'rhdl'
require_relative 'examples/gameboy/utilities/runners/arcilator_runner'

runner = RHDL::Examples::GameBoy::ArcilatorRunner.new(
  hdl_dir: 'examples/gameboy/import', top: 'Gameboy', use_core_mlir: true, jit: false
)
begin
  runner.load_rom(File.binread('examples/gameboy/software/roms/pop.gb'))
  runner.reset
  runner.run_steps(1000)
  p runner.cpu_state
  framebuffer = runner.read_framebuffer
ensure
  runner.close
end
```

## Display Rendering

### LCD Renderer

Pass the 144 rows captured in `framebuffer` above to the renderer.
At 1,000 clocks the display is still blank. To see the title in the
imported design, replace `1000` with `224_394_560`.

```ruby
require_relative 'examples/gameboy/utilities/renderers/lcd_renderer'

renderer = RHDL::Examples::GameBoy::LcdRenderer.new(chars_wide: 80)
puts renderer.render_ascii(framebuffer)
puts renderer.render_braille(framebuffer)
```

## Joypad Input

In the browser, keep the **I/O** tab active and click the LCD if a text
field or button has focus. You can combine multiple touches and keys.
The web runner extends short taps in simulated time while running so
the game can sample them. Leaving the tab or losing focus releases the
buttons.

In the CLI terminal, use normal keyboard mode for gameplay. Escape toggles
command mode when debugging is enabled. Ctrl+C exits. A keypress lasts
0.1 seconds of wall time and repeats extend it. The `--speed` option
sets the number of simulated clocks per terminal update.

For deterministic holds, call `board.runner.inject_key(index)` on a
`HeadlessRunner`, advance the desired number of clocks with
`board.run_steps(clocks)`, then call `board.runner.release_key(index)`.
The game reads the selected group of four active-low inputs at `$FF00`.

| Button | Browser key | CLI key | Runner index | Group | Bit at `$FF00` |
| --- | --- | --- | ---: | --- | ---: |
| Right | Right arrow | Right arrow | 0 | Direction | 0 |
| Left | Left arrow | Left arrow | 1 | Direction | 1 |
| Up | Up arrow | Up arrow | 2 | Direction | 2 |
| Down | Down arrow | Down arrow | 3 | Direction | 3 |
| A | Z or A | A or Z | 4 | Action | 0 |
| B | X or S | S or X | 5 | Action | 1 |
| Select | Shift or Backspace | Backspace | 6 | Action | 2 |
| Start | Enter or numpad Enter | Enter | 7 | Action | 3 |

## File Structure

```
examples/gameboy/
+-- bin/
|   +-- gameboy                 # Main emulator executable
|   +-- gb                      # Short wrapper
+-- hdl/                        # HDL components
|   +-- cpu/
|   |   +-- sm83.rb             # SM83 CPU core
|   |   +-- alu.rb              # ALU
|   |   +-- registers.rb        # Register file
|   |   +-- mcode.rb            # Microcode generator
|   +-- ppu/
|   |   +-- video.rb            # PPU controller
|   |   +-- lcd.rb              # LCD timing
|   |   +-- sprites.rb          # Sprite renderer
|   +-- apu/
|   |   +-- sound.rb            # Audio master
|   |   +-- channel_timing.rb   # Shared channel timing
|   |   +-- dac.rb              # Audio DAC
|   |   +-- channel_square.rb   # Square wave channel
|   |   +-- channel_wave.rb     # Wave channel
|   |   +-- channel_noise.rb    # Noise channel
|   +-- memory/
|   |   +-- dpram.rb            # Dual-port RAM
|   |   +-- spram.rb            # Single-port RAM
|   +-- mappers/
|   |   +-- mappers.rb          # Mapper switcher
|   |   +-- mbc1.rb             # MBC1
|   |   +-- mbc2.rb             # MBC2
|   |   +-- mbc3.rb             # MBC3
|   |   +-- mbc5.rb             # MBC5
|   +-- dma/
|   |   +-- hdma.rb             # DMA engines
|   +-- gb.rb                   # Top-level GB core
|   +-- gameboy.rb              # Handwritten top-level wrapper
|   +-- timer.rb                # Timer/counter
|   +-- link.rb                 # Serial link
|   +-- speedcontrol.rb         # GBC speed control
+-- utilities/
|   +-- hdl_loader.rb           # Source selection
|   +-- import/                 # Importer and wrapper generation
|   +-- runners/                # Ruby, IR, Verilator and Arcilator
|   +-- renderers/              # Display rendering
|   +-- output/                 # Audio output
+-- reference/                  # MiSTer source submodule
+-- import/                     # Generated by the import command
+-- software/
    +-- roms/                   # Test ROMs
```

## Game Boy Color and Super Game Boy

The handwritten model includes CGB features such as the KEY1 speed
switch, a second VRAM bank and color palettes. The board exposes
`is_gbc` and `is_sgb`, but the gameplay regression boots DMG firmware.
It does not establish full CGB compatibility or Super Game Boy features
such as borders, multiplayer and SNES audio.

## References

- [Pan Docs](https://gbdev.io/pandocs/) - Comprehensive Game Boy documentation
- [Game Boy CPU Manual](http://marc.rawer.de/Gameboy/Docs/GBCPUman.pdf)
- [MiSTer Gameboy_MiSTer](https://github.com/MiSTer-devel/Gameboy_MiSTer) - Reference implementation
- [RGBDS Documentation](https://rgbds.gbdev.io/)

## See Also

- [Web Simulator](web_simulator.md#game-boy-runner) - Handwritten DMG board, checkpoints and local cartridges
- [MOS 6502 CPU](mos6502_cpu.md) - 6502 implementation
- [Apple II Emulation](apple2.md) - Apple II system
- [Simulation Backends](simulation.md) - Performance options
- [DSL Reference](dsl.md) - RHDL DSL documentation
