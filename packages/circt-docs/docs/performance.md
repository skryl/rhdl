# Performance Guide

This guide covers RHDL's execution backends, their performance characteristics, and how to benchmark your designs.

## Execution Backends Overview

The table gives illustrative execution rates. For a new native or RTL
design, first install the [pinned compiler](circt.md#install-the-compiler).
Measure cold compilation separately from a repeat run on an existing
payload. Pure Ruby simulation requires no external compiler.

| Backend | Type | Speed | Startup | Best For |
|---------|------|-------|---------|----------|
| Ruby Behavioral | Interpreted | Baseline | Immediate | Development, debugging |
| IR Interpreter | Native (Rust) | ~60K cycles/s | Immediate | Interactive debugging |
| IR JIT | Native (Cranelift) | ~200-600K cycles/s | 0.05-0.5s | Moderate simulations |
| IR Compiler | Native (AOT) | ~1-2M cycles/s | 5-8s | Long simulations |
| Verilator | External (C++) | ~5-6M cycles/s | 10-30s | Maximum performance |
| CIRCT/MLIR (Arcilator) | External (LLVM/CIRCT) | Workload-dependent | Toolchain-dependent | Native RTL parity and benchmarking |

## Comparing a saved execution plan with the previous release

[The benchmark](https://github.com/skryl/rhdl/blob/codex/circt-reorg/script/benchmark_circt.rb) measures host export,
native model loading, 100,000 ticks and peak resident memory separately.
For current revisions, use [the RHDL workspace](circt.md#set-up-the-workspace).
The measurements below link to the original RHDL workflow runs. After
installing the pinned tools and building the Rust compiler, run the benchmark
from the root of each checkout. Use the same version of the script for
both and set `bench` to its absolute path.

```sh
bench="$PWD/script/benchmark_circt.rb"
for design in counter cpu8 mos6502; do
  temp=$(mktemp -d)
  TMPDIR="$temp" bundle exec ruby "$bench" "$design"
  rm -rf "$temp"
done
```

[The paired comparison](https://github.com/skryl/rhdl/actions/runs/52217020642/job/161473906279)
ran `0fc3d6f8` and `ff604f1a` on an AMD EPYC 7763 with Ubuntu 24.04,
Ruby 3.3.14, Rust 1.101.0 and CIRCT `firtool-1.143.0`. It alternated the
two revisions for 12 pairs, pinned the process to one CPU and used an empty
temporary directory per invocation. Each cell gives the median for the
previous JSON path followed by the median for a binary plan. The byte
count covers the simulator input alone. Loading starts with the input
already in memory. The tick benchmark resets each design and runs it
without a program or ROM. Peak memory is the Ruby process’s high-water
mark. It excludes child processes such as `rustc`.

| Design | Simulator input (bytes) | Cold export (ms) | Repeat export (ms) | First load (ms) | Cached load (ms) | 100k ticks (ms) | Peak MiB |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Counter | 2,561 → 733 | 208 → 244 | 1.31 → 0.69 | 80 → 80 | 0.32 → 0.19 | 1.43 → 1.40 | 48.8 → 47.3 |
| 8-bit CPU | 82,272 → 22,600 | 270 → 306 | 30.98 → 8.48 | 211 → 187 | 3.96 → 1.64 | 14.40 → 14.44 | 52.0 → 49.6 |
| MOS 6502 | 513,395 → 86,695 | 581 → 621 | 207.06 → 47.55 | 1,313 → 1,392 | 21.57 → 6.92 | 58.59 → 54.34 | 74.3 → 65.7 |

Cold export took 36–40 ms longer. Both revisions verify the module. The
new path also reads the verified hierarchy in a host process, writes a
plan and a manifest and checks their hashes. Repeat exports saved 48–77%
and cached loads saved 40–68%. First native load took 6% longer on
the MOS 6502.

[A separate profile](https://github.com/skryl/rhdl/actions/runs/52219256252/job/161481038862)
on an AMD EPYC 9V74 measured the host read, including process startup and
conversion to Ruby objects. Each number is the median of nine fresh
processes. The host read runs once per cold export. The location column
counts the bytes added by the Ruby emitter to identify source statements.

| Design | MLIR, previous → current (bytes) | Locations (bytes) | Host read (ms) | Plan with manifest (bytes) |
| --- | ---: | ---: | ---: | ---: |
| Counter | 1,352 → 1,527 | 175 | 32.3 | 2,413 |
| 8-bit CPU | 57,969 → 65,059 | 3,968 | 48.1 | 24,748 |
| MOS 6502 | 495,626 → 511,674 | 11,976 | 138.5 | 90,573 |

The plan alone uses 71–83% fewer bytes than the previous JSON input.
For a small design like the counter, the 1,680-byte manifest accounts for
most of the saved model. The figures exclude optional debug maps and
native libraries.

The [host startup check](https://github.com/skryl/rhdl/actions/runs/52215583436/job/161469306525)
measured a median of 25 ms to inspect a simple module with 141 libraries
loaded, compared with 109 ms for the conversion host with 394 libraries.
Only the import passes that convert control flow or initializers need
the larger host.

[An eight-pair experiment](https://github.com/skryl/rhdl/actions/runs/52215920155/job/161470371769)
traced the earlier first-load regression to compiling generated Rust.
The new plan reduced parent process CPU time from 33.1 ms on a saved
JSON input to 6.5 ms. Compiling the generated Rust took 1,193 ms, up
from 1,011 ms. The native tick function and the instruction loops each
forced a copy of the register sampling code. The generator now lets
`rustc` decide when to share it.

[Five trials per board](https://github.com/skryl/rhdl/actions/runs/52216663630)
compared only the inlining change on the branch using Rust 1.100.1.
Removing forced inlining cut median Rust compilation time by 27% on
Apple II, 8% on MOS 6502 and 5% on RISC-V. The Game Boy run served
as a control because it uses a separate path without this helper.
Each board matched all 50 register samples across variants. The
RISC-V and Game Boy samples included only the program counter.

## Compiling large register banks

In the [SPARC64 matrix](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/sparc64/runners/ir_runner_mlir_opt_matrix_spec.rb),
the first variant starts from fresh Verilog, flattens and canonicalizes the
design, raises it to Ruby and emits new MLIR. The compiler samples 6,914
register inputs in Rust. The host handles the remaining slots, including
wide values. Previously a single generated function contained
[100,609 lines](https://github.com/skryl/rhdl/actions/runs/52238214636/job/161541402284).
When the full suite ran three workers, one
[25-second interval](https://github.com/skryl/rhdl/actions/runs/52235527958/job/161532849983)
saw the compiler grow from 1,196 to 12,538 MiB of resident memory just
before the runner shut down.

The [new generator](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-runtime/ir/ir_compiler/src/core.rs)
splits large scheduled samplers into functions of at most 256 inputs.
Each function reads the same pre-edge signals and fills the original
positions in the next-state buffer. The simulator commits state after
sampling finishes. The boundary test checks that two helpers can use a
shared expression across an edge even when the first slot belongs to the
host.

[Measurements on one AMD EPYC 7763](https://github.com/skryl/rhdl/actions/runs/52239472926/job/161545408381)
used the same MLIR and separate empty compiler caches. All four used
`rustc` at optimization level 2 with 64 code generation units. Compile
time and peak resident memory cover a single cold `rustc` process per
configuration. Simulation time is the median of three runs.

| Inputs per function | Functions | Rust source (bytes) | Compile (s) | Peak GiB | 4,096 clocks (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| All | 1 | 6,347,605 | 881.74 | 14.78 | 2.093 |
| 256 | 28 | 7,891,935 | 219.10 | 1.05 | 2.071 |
| 512 | 14 | 7,287,677 | 201.22 | 1.17 | 2.076 |
| 1,024 | 7 | 7,043,559 | 345.47 | 1.68 | 2.075 |

The 256-input limit gave the lowest peak memory. It repeats some shared
expressions across functions, increasing generated source size by 24%.
All configurations agreed at eight snapshots of all 7,401 signal slots
per run, and on all 1,321 bus transactions. These measurements cover
startup. The [dual-core test](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/sparc64/integration/multicore_spec.rb)
separately checks completion and each acknowledged transfer against the
staged Verilog. The [full SPARC64 integration run](https://github.com/skryl/rhdl/actions/runs/52240996414/job/161550195299)
passed all 37 examples. Its three cold Rust builds each sampled 6,929
inputs in 28 functions and peaked at 1.23, 1.41 and 1.74 GiB respectively.

## Native trace buffers

The Ruby wrappers copy trace data out of temporary native buffers. Each
wrapper now releases the buffer as soon as it has copied the result. This
also covers exceptions and early returns. The small reusable signal buffers
stay with the simulator until Ruby collects it.

The [Ruby 3.3 check](https://github.com/skryl/rhdl/actions/runs/52236462600/job/161535793840)
ran each wrapper in a fresh process. A callback supplied one MiB to
`trace_to_vcd` on every read. After three warmup reads, the check measured
resident memory across 128 reads, verified every copy and ran garbage
collection every four reads. Both processes grew by 130 MiB at `333013ac`
and 2 MiB at `4ce2c05e`. The [Ruby 3.1 check](https://github.com/skryl/rhdl/actions/runs/52236462600/job/161535793769)
saw 132 MiB of growth before the fix and none afterward. The
[regression tests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/sim/native/abi_spec.rb) check buffer
ownership directly, so they do not depend on operating system memory
accounting.

## Benchmarking Rake Tasks

RHDL includes rake tasks for benchmarking different system configurations:

### MOS 6502 CPU Benchmark

Benchmarks the MOS 6502 CPU running Karateka game code with memory bridging:

```bash
bundle exec rake bench:native[mos6502]             # Default: 5M cycles
bundle exec rake bench:native[mos6502,1000000]     # Custom: 1M cycles
```

**Sample Results (1M cycles):**

| Backend | Init Time | Run Time | Rate | Speedup |
|---------|-----------|----------|------|---------|
| Interpreter | - | - | - | (skipped >100K) |
| JIT | 0.06s | 4.32s | 0.23M/s | 1.0x |
| Compiler | 7.88s | 0.63s | 1.58M/s | 6.8x |
| Verilator | ~15s | ~0.18s | ~5.6M/s | ~24x |

### Apple II Full System Benchmark

Benchmarks the complete Apple II system (CPU + memory + I/O) running Karateka:

```bash
bundle exec rake bench:native[apple2]              # Default: 5M cycles
bundle exec rake bench:native[apple2,1000000]      # Custom: 1M cycles
```

**Sample Results (1M cycles):**

| Backend | Init Time | Run Time | Rate | Speedup |
|---------|-----------|----------|------|---------|
| Interpreter | - | - | - | (skipped >100K) |
| JIT | 0.05s | 17.38s | 0.06M/s | 1.0x |
| Compiler | 6.46s | 3.62s | 0.28M/s | 4.8x |
| Verilator | ~20s | ~0.18s | ~5.6M/s | ~97x |

### GameBoy Benchmark

Benchmarks the GameBoy running Prince of Persia ROM for a specified number of frames:

```bash
bundle exec rake bench:native[gameboy]             # Default: 1000 frames
bundle exec rake bench:native[gameboy,100]         # Custom: 100 frames
```

**Sample Results (100 frames / 7M cycles):**

| Backend | Init Time | Run Time | Speed | % Real-time |
|---------|-----------|----------|-------|-------------|
| IR Compiler | 5.63s | 5.51s | 1.27 MHz | 30.4% |
| Verilator | ~15s | ~1.2s | ~5.8 MHz | ~138% |

The GameBoy runs at 4.19 MHz, so backends achieving >100% can run faster than real hardware.

### Gate-Level Benchmark

Benchmarks low-level gate simulation:

```bash
bundle exec rake bench:native[gates]        # Gate-level toggle benchmark
bundle exec rake bench:native[cpu8bit]      # 8-bit CPU FastHarness benchmark
```

### Web WASM Backend Benchmarks

The Apple II and RISC-V tasks benchmark the Rust compiler, Arcilator and Verilator WASM modules with Bun.

```bash
bundle exec rake bench:web[apple2]          # Apple II web WASM benchmark
bundle exec rake bench:web[apple2,5000000]  # Apple II custom cycle count
bundle exec rake bench:web[riscv]           # RISC-V xv6 web WASM benchmark
bundle exec rake bench:web[riscv,100000]    # RISC-V custom cycle count
```

To require all three backends, use
`RHDL_BENCH_BACKENDS=compiler,arcilator,verilator bundle exec rake 'bench:web[apple2,10000]'`.
Without the variable the task discovers available backends. It checks the
runner kind, loaded byte counts, warmup and measured cycle counts. A failed
run or a missing explicitly selected backend returns an error after the
summary. A legacy module that cannot report completed cycles cannot be
timed by these tasks.

### Game Boy in Chromium

The Game Boy benchmark uses the production web application in headless
Chromium. Install the [build prerequisites](web_simulator.md#build-pipeline) first.

```bash
(cd web && bun install --frozen-lockfile && bunx playwright install chromium --only-shell)
bundle exec rake 'bench:web[gameboy]'    # Three samples per backend
bundle exec rake 'bench:web[gameboy,5]'  # Five samples per backend
```

The benchmark uses the handwritten Game Boy running Prince of Persia.
Each backend restores its own Level 1 state. During warmup the game must
sample Down and draw the expected image. A run fails if the PC, frame
counter or SHA-256 of the complete 160 × 144 LCD diverges between backends
at a comparison point.

* `rawFps` is the median rate for six simulated frames per sample, with
  70,224 dots per frame and up to 4,096 dots per call to the WASM runner.
  The debugger and rendering are paused.
* `uiFps` is the median rate of completed hardware frames with the normal
  Run loop, display and debugger active. Each sample counts all hardware
  frames completed by the first repaint after at least six frames. The
  benchmark verifies that the worker is active at every sample and fails
  if the simulation falls back to the main thread.

Use the same browser build and an idle machine when comparing changes.
The output includes individual samples so scheduling delays are visible.

#### Checking live Game Boy presentation

The [live benchmark](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/bench/gameboy_live_bench.ts) drives the focused
Game Boy canvas with Right, Down and Right from Level 1. It uses the
ordinary **I/O** tab with its live debugger, tracing off and the other
panels hidden. Include the production bundle and Chromium prerequisites
above.

```bash
bundle exec rake web:check
(cd web && bun run bench:gameboy:live 180 24 30)
(cd web && bun run bench:gameboy:live 600 24 native)
```

The first benchmark measures 180 complete frame periods following 24 warmup
periods and requires 30 FPS. The second checks at least 600 periods at
native DMG pace. It requires at least 60 direct frames/s of clock headroom
and a live time within one refresh of the physical DMG clock. At
4,194,304 dots/s and 70,224 dots per frame this means 59.7275 Hz.
The expected 600-frame interval lasts about 10.046 seconds.

A fourth argument selects `verilator` (default),
`arcilator` or `compiler`. Use zero for the target to keep correctness
checks while reporting a slower result.

* `modelFps` divides the actual dot count by 70,224 and elapsed wall time.
* `submittedFps` counts distinct hardware frame IDs sent to the LCD canvas.
  `observedFps` counts IDs observed by animation callbacks. The first
  observed ID starts the timer. Idle screens may have unchanged pixels.
* `simulatedMs` totals the actual WASM clock calls. `clockSpanMs` measures
  elapsed time between those boundary clocks, including any worker stalls.
  `workerDots` counts all published worker clocks, including warmup.
* `idleCallbacks` counts animation callbacks with no new LCD image. This
  is normal when the monitor refresh rate exceeds the hardware rate.
* `display.intervalsMs` includes every animation callback. The
  `stats.intervalsMs` buckets count only intervals between fresh images.
  On idle callbacks, `display.waitingForClock` counts how often the page
  polled before the next complete frame finished computing. `afterClock`
  counts the rest, which can include worker delivery and pacing delays.
  The lead times measure the interval from the end of that frame's WASM
  clock call to its observation by the benchmark.
  Set `RHDL_GAMEBOY_IDLE_TRACE=1` to log each idle callback and the
  next expected frame after the measurement. Positive `clockLagMs`
  means the worker was still computing when the page polled. A negative
  value gives the time since that clock call finished. This diagnostic
  leaves hardware signal tracing off.
* `p95FrameMs` and `longestFrameMs` measure intervals between observed IDs.
  A positive target also requires no omitted or duplicated presentations.
* `latency` reports time from each test key event to a clock batch with
  the new pin levels and to the first sampled guest response at FF8B.
* `directFps` times a separate replay of those exact controls and clock
  offsets. Each comparison includes the full 160 × 144 image. Restoring the
  initial state, hashing pixels and running comparison engines are outside
  the live timing interval.

The first scheduled Verilator implementation, with simulation and input
on the main thread, delivered 45.01 visible FPS over 600 periods in
Chromium 145 on two reserved AMD EPYC 9V74 logical CPUs. Direct replay
reached 74.20 FPS. Limiting the browser to a single CPU on the shared
host gave 29.57 visible FPS in a separate 600-period run. Both presented
every hardware frame. See the [measurement report](https://github.com/skryl/rhdl/blob/codex/circt-reorg/prd/2026_12_27_gameboy_browser_performance_prd.md)
for timing, clock counts and host conditions.

The worker version presented **58.84 and 56.87 FPS** in two 600-period
trials on three reserved logical CPUs of the same host. The corresponding
direct replays ran at 99.48 and 95.25 FPS. Every LCD frame reached the
canvas once and appeared in the animation callback observations. Both
runs missed the stricter native timing target. Gaps between callbacks
reached 84 and 165 ms, even with frames ready to display.

The worker can prepare up to three frames in advance. In these trials
the four direction changes reached a hardware clock call in 0.99–29.93 ms.
The benchmark observed the guest's response in FF8B after 66.39–66.60 ms.
This includes the queue, the game's input polling and the wait for the
next sampled VBlank. See the [native clock report](https://github.com/skryl/rhdl/blob/codex/circt-reorg/prd/2026_12_27_gameboy_native_clock_prd.md)
for the individual trials and browser timing limits.

A later run with optimized live counters delivered **59.41 FPS** on the
same three-CPU setup. Scheduled Verilator alone ran at 114.05 FPS. The
browser presented all 600 new frames once each and took 54 ms longer
than the DMG clock allows. That exceeds the one-frame timing tolerance.

Three repeats on the integrated build at `337cbc9b` delivered **59.80,
59.51 and 58.83 FPS**. The first passed the native timing check. The
other two finished 37 and 153 ms late. All 1,800 new frames appeared
once each. The three replays per trial matched every LCD image, frame
ID, program counter and button sample. The results show that this host
can reach native speed, with variation between runs.

### Game Boy performance after the CIRCT migration

The [verified browser build](https://github.com/skryl/rhdl/actions/runs/52217020642/job/161480655174)
presented all 600 frames once each in 10.033 seconds, or **59.80 FPS**.
The 95th percentile display interval was 16.725 ms. Chromium 145 used the
default scheduled Verilator worker on an AMD EPYC 9V45. Replaying the
same inputs without pacing gave matching frame numbers, program counters,
guest input bytes (`$FF8B`) and LCD hashes at all 601 observations,
including the start. Scheduled Verilator ran at 180.55 FPS, plain Verilator
at 14.59 and Arcilator at 6.67. These rates measure simulation capacity.
The live worker paces the display to the Game Boy clock.

The shorter Level 1 comparison included the Rust compiler. During one
six-frame sample per backend, the UI ran at 60.02 FPS on scheduled
Verilator, 6.32 on Arcilator and 1.61 on Rust. All three matched the
program counter, frame number and LCD at four checkpoints. Use the
600-frame run to evaluate sustained display timing.

In separate 600-frame trials, all six tabs sustained 59.80–59.81 FPS.
Tracing cost the most on the schematic. It increased main-thread task
time from 2.41 to 5.27 ms per frame and worker clock time from 6.59
to 9.20 ms. The threads run concurrently, so their times can overlap.

| Active tab | Main, tracing off (ms) | Main, tracing on (ms) | Worker, tracing off (ms) | Worker, tracing on (ms) |
| --- | ---: | ---: | ---: | ---: |
| I/O | 1.28 | 1.78 | 6.37 | 6.49 |
| Components | 2.02 | 2.29 | 6.32 | 6.55 |
| Waveform | 1.61 | 2.54 | 6.72 | 6.75 |
| Schematic | 2.41 | 5.27 | 6.59 | 9.20 |
| Memory | 1.42 | 1.71 | 6.31 | 6.42 |
| Editor | 1.29 | 1.54 | 6.62 | 6.55 |

These are averages per displayed frame from one run per setting. An
[earlier run](https://github.com/skryl/rhdl/actions/runs/52187684281/job/161385183756)
on a different host measured 56.61 FPS with schematic tracing. To compare
changes, repeat both settings on the same machine.

```bash
(cd web && bun run bench:gameboy:tabs 600 24 01)
```

The [panel activity test](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/test/integration/renderer_visibility.test.ts)
checks the cost of live signal and wire updates separately. It counts
draws, DOM updates, geometry copies and display requests, and exercises
both trace settings. Run it from `web/` after building the simulator.

```bash
RHDL_REQUIRE_CHROMIUM=1 bun test test/integration/renderer_visibility.test.ts
```

## Backend Selection Guide

### When to Use Each Backend

**Ruby Behavioral**
- Developing new components
- Interactive debugging with detailed error messages
- Small test cases where performance isn't critical
- Validating correctness before synthesis

**IR Interpreter**
- Interactive CPU debugging with breakpoints
- Small simulation runs (<100K cycles)
- When you need visibility into instruction execution

**IR JIT (Cranelift)**
- Moderate length simulations (100K - 10M cycles)
- Good balance between startup time and sustained speed
- Running games interactively

**IR Compiler (AOT)**
- Long simulations (>1M cycles)
- Full system simulation
- When compilation time is acceptable for faster execution
- Batch testing

**Verilator**
- Maximum performance requirements
- Reference validation against RTL
- Running complex games at real-time or faster
- When you need cycle-accurate RTL simulation

**CIRCT/MLIR (Arcilator)**
- Native RTL simulation using FIRRTL/MLIR lowering
- Cross-validating behavior against Verilator and IR compiler backends
- Useful when your flow is already based on CIRCT tools (`firtool`, `arcilator`)
- Similar startup/runtime tradeoffs to other external RTL backends

### Performance vs. Startup Tradeoff

The backends have an inverse relationship between startup time and runtime performance:

```
                  Startup Time
Fast ←───────────────────────────────────→ Slow
 │                                           │
 │  Interpreter   JIT    Compiler  Verilator/CIRCT │
 │      ↓          ↓         ↓         ↓     │
 │    Slow      Medium    Fast     Fastest   │
 │                                           │
Slow ←───────────────────────────────────→ Fast
                  Runtime Speed
```

**Rule of thumb:**
- For <100K cycles: Use Interpreter or JIT
- For 100K-1M cycles: Use JIT
- For 1M-10M cycles: Use Compiler
- For >10M cycles: Use Verilator or CIRCT/MLIR (if available)

## Building Native Extensions

Native backends require the Rust toolchain. Build all extensions with:

```bash
bundle exec rake native:build    # Build all Rust extensions
bundle exec rake native:check    # Verify availability
```

The build process compiles:
- ISA Simulator Native (MOS 6502)
- Netlist Interpreter (gate-level)
- Netlist JIT (gate-level Cranelift)
- Netlist Compiler (gate-level SIMD)
- IR Interpreter
- IR JIT (Cranelift)
- IR Compiler (AOT)

## Installing Verilator

Verilator provides the fastest simulation by compiling Verilog to optimized C++:

```bash
# Ubuntu/Debian
sudo apt-get install verilator

# macOS
brew install verilator

# Verify installation
verilator --version
```

When Verilator is available, it's automatically included in benchmark comparisons.

## Installing CIRCT/MLIR Tools

Run `bundle exec rake deps:circt` to install and verify the pinned CIRCT tools on supported Linux and macOS hosts.
The installer downloads `firtool-1.143.0` with its matching LLVM tools and checks the archive's SHA256 digest.
If you already have a complete toolchain, the installer leaves it in place. Use the same release as CI
to avoid differences in LLHD syntax or the Arcilator runtime interface.

```bash
export PATH="$HOME/.local/bin:$PATH"
firtool --version
arcilator --version
llc --version
```

Availability and packaging vary by platform; see CIRCT release/install docs for your environment.

## Interpreting Benchmark Results

### Key Metrics

- **Init Time**: Time to initialize the backend (includes JIT/AOT compilation)
- **Run Time**: Time to execute the specified cycles
- **Rate**: Cycles per second (higher is better)
- **Speed**: For GameBoy, percentage of real hardware speed (4.19 MHz)

### Factors Affecting Performance

1. **Circuit Complexity**: More gates/signals = slower simulation
2. **Memory Access Patterns**: Frequent memory operations add overhead
3. **Backend Optimization Level**: Compiler > JIT > Interpreter
4. **Hardware**: CPU speed, cache size, SIMD support (AVX2/AVX512)

### Typical Performance Ranges

| System | IR JIT | IR Compiler | Verilator |
|--------|--------|-------------|-----------|
| MOS 6502 (CPU only) | 200-300K/s | 1.5-2M/s | 5-6M/s |
| Apple II (full system) | 50-100K/s | 250-400K/s | 5-6M/s |
| GameBoy (full system) | 400-600K/s | 1-1.5M/s | 5-6M/s |

## Profiling Tips

### Identifying Bottlenecks

1. **Compare backends**: Large JIT-to-Compiler speedup suggests bytecode overhead
2. **Check init time**: Long init suggests complex IR generation
3. **Monitor memory**: High memory usage may indicate inefficient signal storage

### Optimizing Designs

1. **Reduce hierarchy depth**: Flatter designs simulate faster
2. **Minimize wire fan-out**: High fan-out increases update propagation
3. **Use registers wisely**: Excessive registers add clock overhead
4. **Batch operations**: Process multiple test vectors with SIMD backends

## See Also

- [Simulation](simulation.md) - Detailed backend documentation
- [Gate-Level Backend](gate_level_backend.md) - Gate-level synthesis and simulation
- [CLI Reference](cli.md) - Command-line tools
