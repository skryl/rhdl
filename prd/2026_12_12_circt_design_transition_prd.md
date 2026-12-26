# Verified CIRCT design and consumer cutover

**Status** In Progress, 2026-12-12

## Context and goals

At `002c650`, the default suite passed but the branch review found 18
failing checks, including repeated native backend failures. A design compiled
through MLIR could give a different result from its flattened JSON. Establish
one verified elaboration for DSL and imported HDL, require the pinned CIRCT
release when compiling, preserve tool-free execution of compiled payloads
and pure Ruby simulation, and ship tested web binaries.

## Non-goals

Rewriting native execution engines, embedding LLVM in the browser, implementing
unrelated pending hardware features, publishing a release or merging the PR.

## Phased plan and exit criteria

- [x] **Correctness.** Reproduce signedness loss, two-state predicate parsing,
  omitted defaults, conflicting specializations, port collisions, wide I/O
  truncation and zero-file CLI success. Compare independent expected vectors,
  native execution and generated Verilog. All focused checks must pass.
- [x] **Consumers.** Reproduce WASM payload rejection, empty web metadata,
  stale runner APIs and six duplicate assets. Consolidate native normalization,
  migrate consumers, rebuild the checked-in binaries from current fixtures
  and test creation and execution. Require clean hygiene and web checks.
- [x] **Canonical compilation.** Demonstrate bypasses with focused regressions.
  Introduce a verified design, unify hierarchy and lowering, preserve typed
  views for existing callers, retire redundant paths and bound cache use.
  Require equivalent traces and fresh regeneration alongside source reuse.
- [ ] **Final verification.** Run the full local default suite, opt-in checks,
  native tests, web and example checks, external reproduction and GitHub CI.
  Record any unavailable hardware separately and close this checklist only
  after verifying the resulting revision.

## Acceptance and risks

Require existing and new regression tests to pass with real tools. Verify
signed boundaries, wide buses, defaults, clocks, memory, parameterized modules
and import round-trips. Test both fresh and cached artifacts. Compare cold
and warm compilation, peak memory, output sizes and execution against the
baseline. Investigate regressions above 10%. Check that missing tools produce
diagnostics and that verified compiled payloads remain runnable without CIRCT.
Large designs risk excessive serialization and memory use. Retain sharing,
streaming serialization and bounded immutable caches. Web artifacts risk
drifting from their inputs. Check content hashes as well as actual simulation.

## Verification notes

- **Correctness** — The initial focused run reproduced 17 failures. After
  the fixes, 324 CIRCT, simulator input, netlist and CLI checks passed.
  The 30 CLI generation and export tests also passed, including a full
  library and example export. Standalone export wrote 66 Verilog files.
- **Consumers** — All 33 native Rust unit tests passed. Disk boot reached
  the reference Karateka bytes and a running CPU in RAM through the real
  Apple II controller. The reference snapshot took 170.6 million cycles,
  so the stress test now allows 30 minutes on shared runners.
- **Canonical compilation** — The 288 gate-level checks passed with
  generic typed lowering. A separate sibling-port regression reproduced
  the missing 8-bit CPU stack flags and now passes in all three paths.
- **Clock and memory parity** — The first derived-clock and initialized-ROM
  run failed 8 of 18 cases. All 18 now pass through both MLIR and JSON, with
  one edge schedule across the three native backends. The wider design gate
  passed 78 tests, including jump, stack, program load and memory regressions.
- **HDL consumers** — The native RISC-V runners diverged on instruction 431
  because kernel literals were missing in the data view. Both now match the
  compiler through 5,000 instructions, boot xv6 and execute a UART echo.
- **Verified design** — All 20 standalone branch review checks now pass.
  The reproduction verifies and exports 57 library components, compares
  signed instructions, wide I/O, defaults and mixed-width specializations,
  and opens the CPU payload in both checked-in WASM engines.
- **Web** — Rebuilt the interpreter, five AOT compilers and four HDL
  simulators. The verification task exercises every binary and checks
  fresh design, wrapper and Rust hashes. The 416 web unit tests, all 18 real
  browser scenarios, TypeScript, hygiene and the production package checks
  passed. CI now verifies the checked-in artifacts and deployment hashes.
- **Import** — Compared all 75 Game Boy source components to independently
  regenerated mixed sources and a fresh raised hierarchy. All 29 import
  and roundtrip checks passed. The disk loader now evaluates each file once.
- **Native** — Built and checked all seven extensions. All 40 native CIRCT
  unit tests and 83 focused array, memory and execution checks passed. JSON
  and MLIR use the same native graph and clock schedule. Both the scalar and
  pipeline RISC-V models reached an xv6 UART shell in all four tested modes.
  The extra 16 Linux compiler checks passed with `RHDL_LINUX_INCLUDE_COMPILER=1`.
- **Shift boundaries** — A check against Ruby integers found that the Rust
  compiler clipped a shift by 128 to 127, clipped 256 to 255 and ignored high
  words of a wide shift count. Three of nine new regression cases failed.
  After correcting the emitted code, all nine passed through MLIR and JSON.
  The wider run passed 169 tests. Independent vectors checked 105,294 native
  arithmetic results across 18 widths from 2 to 512 bits. All matched.
- **Packaging** — Built and unpacked a gem outside the source directory.
  The unpacked CLI exported Counter, `circt-opt` accepted its MLIR and the
  unpacked library emitted a native runtime payload.
- **Static bundle** — A browser run following the server tests exposed
  repeated 404s for the development reload endpoint. The server now adds
  the script to index responses only. All 80 Rake interface examples passed.
  A live server check covered GET, HEAD, assets and isolation headers. The
  static index checksum was stable across the tests and three consecutive
  browser runs passed the memory and console assertions.
- **Native HDL trace** — SPARC64 initially lost the high word of a
  Wishbone input and returned zero when reading by index. Both hardware
  simulators now preserve all 64 bits through named I/O, indexed I/O and VCD.
  Both full-chip trace tests and 213 runner, ABI and trace tests passed.
  Four injected incorrect results with empty traces reproduced a gap in
  parity checks. All four now fail on the independent mailbox expectation.
- **Interrupt delivery** — The compiled AO486 reached the DOS 6.22 shell
  and reported a divide overflow on keyboard input. All three backends
  originally sampled interrupt vector zero when IRQ0 was acknowledged.
  They now keep the vector stable until the rising edge on which the CPU
  consumes it. Only the guest timer handler updates the BIOS clock.
  Dispatching an extra IRQ1 for a translated BIOS key lost the first
  character. The three interrupt cases, 100 PIT periods with interrupts
  masked and five keyboard cases all passed after the corrections.
- **Strict runtime imports** — Unsupported `sv.verbatim` initially passed
  the AO486 runtime import. A corrupted SPARC64 manifest stopped staging.
  Both strict-mode tests and all four staging tests passed after the fix.
  Two concurrent SPARC64 builders agreed on the same 190 files. Strict
  SPARC64 import loaded 490 modules without diagnostics. The AO486 import
  and hierarchy checks covered 55 modules.
- **Game Boy comparisons** — The previous tests could accept an incomplete
  run with matching early trace samples. Six regression cases exposed
  missing checks. The harness now compares the last CPU state, the full
  cycle count and the video frames. All eight helper examples and all
  three Verilator runs at four million cycles passed.
- **Web reproducibility** — Six Arcilator compilations of identical
  RISC-V input differed only in the order of named model globals. Five
  tests reproduced nondeterministic metadata and local paths in the
  build inputs. All 69 web task tests passed after restricting sorting to
  adjacent model metadata and remapping paths for C++ and Rust.
  Two binary checks still found generated Rust paths under a temporary
  directory. Moving the generated module into Cargo's build directory
  fixed those leaks. Two consecutive builds produced identical hashes
  for all ten simulators and their stamp. TypeScript, 416 web tests,
  hygiene, design verification and production package checks passed.
- **Memory ports** — Twelve failures exposed dropped read latency, an
  enable parsed as a clock name and unchecked timing settings. Another
  nine covered writes without an explicit enable. All three engines
  now sample one-cycle reads before writes. The strict importer and
  native MLIR frontend reject unrepresentable memory configurations.
  Three further failures showed that a failed import could install a
  partial class and a verified design could silently raise no classes.
  The import and raise suite passed all 162 checks after correction.
- **Game Boy falling edges** — The long compiled run reached the same
  boot loop as the staged design but the LCD stayed off. A short
  diagnostic reproduced a register value of 0 instead of 145 on all
  three engines. The native bus and unbatched Ruby drivers now step
  both clock edges. Batched compilation preserves clock state across
  calls. All 229 focused import, memory, bus and engine checks passed.
- **Large hierarchies** — A parallel SPARC64 run exceeded 240 seconds
  during export. Profiling the 490-module hierarchy showed repeated
  linear searches for signal widths and sequential targets. The same
  workload now uses indexes and a streaming JSON generator. Measured
  CPU time for design construction fell from 19.37 to 9.29 seconds and
  serialization fell from 45.70 to 28.08 seconds. The 84,648,847-byte
  payload retained its SHA-256. Four additional designs, including the
  raised Game Boy, produced byte-identical payloads. The focused
  serialization and simulation suite passed 153 examples.
- **SSA names** — A user input named `u__y_8` collided with the name
  generated for an 8-bit child output. The emitter now reserves instance
  outputs alongside the module's declared names. All 401 CIRCT examples
  passed. The only change to the SPARC64 assembly was the resulting
  disambiguation of one definition and its use.
- **Named memory banks** — A fresh import caught a regression masked by a
  process that loaded the old timing parser. CIRCT emitted 15 named memory
  banks in the W1 import. The strict timing parser rejected the display name
  before the latency fields, leading to 448 SPARC64 failures in CI.
  Six tests reproduced the problem across both representations and all
  three engines. The parsers now use the SSA identity even when display
  names repeat. Unmasked writes remain valid with a mask width in the type.
  An explicit partial write mask is rejected. All 121 native input and
  design parity checks and the 206 import and cleanup checks passed.
  Each shared test import now publishes a complete inventory or retains
  its original diagnostic. Both negative cases passed. W1 and S1Top
  passed all four inventory and Verilator comparisons within the existing
  time limits, followed by 31 passing runner, loader and session checks.
- **AO486 interaction** — A real terminal test at 937 cycles per frame
  verified the debug display, cursor restoration and terminal settings for
  all three engines. The CLI also exposed a transient prompt between DOS
  startup commands. Two failures reproduced the premature display and
  absent prompt accessor. All 56 CLI and integration checks passed after
  comparing consecutive guest displays independently of debug output.
- **SPARC64 regression** — The parallel scope initially exceeded the
  240-second export limit on W1 and S1Top. The optimized serializer and
  module lookup cleared both cases. All 572 examples passed with the
  standard limits and no pending cases.
- **Checked-in binaries** — After the memory timing fix, two consecutive
  web builds produced identical hashes for every simulator and the build
  stamp. The 416 unit tests, TypeScript check and hygiene check passed.
  `web:check` verified all ten simulators in the production bundle.
- **Import options** — OptionParser accepted the retired `--tool` selector
  as an abbreviation for `--tool-arg`. The old LLHD switch also printed a
  Ruby backtrace. Three failing cases now return one-line diagnostics.
  A real import exercises repeatable arguments with both option syntaxes.
  The 71 CLI import and export checks passed.
- **Concurrent discovery** — The parallel run executed RegisterLoad in
  two workers at once. One failed to find the output file. A separate
  concurrent test returned Counter for both RegisterLoad and Counter.
  Each firtool invocation now owns a temporary directory. The sequential
  and parallel tasks omit the seven suite loaders from directory
  discovery. Explicit file invocations still work. All 81 task interface
  checks and all 161 examples in the standalone sequential circuit suite
  passed. Compared with the old collection, 697 repeated runs came from
  62 HDL files. No distinct example was lost.
- **Native build verification** — A fresh build followed by a check in
  one Rake invocation reported five missing extensions and exited zero.
  Six failing checks covered target selection, stale availability and
  error propagation. Two more exposed in-place replacement of a loaded
  library and a probe terminated by a signal. The build now renames the
  staged file and checks the selected ABIs in a fresh process. All seven
  libraries passed together. An isolated installation failed the Rake
  check for an absent library, an invalid shared object and an unknown
  target. All 107 native task and Rake interface examples passed.
