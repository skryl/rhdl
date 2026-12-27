# Verified CIRCT design and consumer cutover

**Status** Completed 2026-12-27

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
- [x] **Final verification.** Run the full local default suite, opt-in checks,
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

### Release verification at `1930d45f`

The [pull request checks](https://github.com/skryl/rhdl/actions/runs/52114420019)
passed on the code revision. They included 6,093 default Ruby examples,
55 Rust tests, 522 web unit tests, 15 Chromium cases and verification
of all 12 checked-in simulators.

- Two workers ran the 6,093 standard examples and all 558 additional
  opt-in cases in 3 h 38 min 23 s with seed `55682`. All 6,651 passed,
  split 2,996 and 3,655. The event logs matched the discovered examples
  by source, line and full description, including duplicate descriptions.
  There were no pending tests, retries or missing cases. Both workers
  used the frozen lock with JSON 2.21.2, ERB 6.0.7 and Prism 1.9.0.
- On the Level 1 happy path all four Game Boy executions matched the
  expected 17 LCD hashes. The clock, frame ID, LY and PC for each
  of the 68 logged checkpoints matched the corresponding reference run.
  For the import, fresh elaboration of the 76 generated Ruby files
  reproduced all 6,954,161 bytes of verified simulator MLIR. The earlier
  one-pixel difference from PyBoy at the falling-floor checkpoint is
  shared by the hardware models.
- Both SPARC64 profiles reproduced the full 11,802,362-byte and
  38,655,368-byte exports byte for byte. All four matrix variants
  imported the source, raised it to Ruby and regenerated MLIR. Both
  backend builds succeeded for each variant. All 12 MLIR digests and
  all 11 port widths matched the independent reference. The SPARC64 and
  RISC-V threaded comparisons ran with their original settings throughout.
- Two isolated runs of the RISC-V Verilator threading check compared
  the program counter and registers x1 to x3 after the full 200,000 cycles.
  Both passed without adjusting CPU affinity or timeouts. With output
  enabled, the default model took 0.603 s and the four-thread model
  took 1.931 s on this host.
- `bundle exec rake native:build native:check` succeeded. All seven
  crates passed `cargo test --locked --offline` with 55 tests in total.
  The unpacked gem matched all 647 release entries, including 13 symlinks
  and 25 guides. A clean interpreter built from the gem ran a 257-bit ROM
  from verified MLIR and from a cached payload. With an empty `PATH`,
  cached execution and a Ruby ALU still worked and compiling a new
  design reported the missing tool.
- `bundle exec rake hygiene:check web:check`, TypeScript, all 522 web
  unit tests and all 31 Chromium cases passed locally. A second build
  from a clean archive reproduced the page, UI, five worker scripts,
  all 12 simulator binaries and the fixture contents. Of 228 files,
  214 matched byte for byte. The remaining differences were confined to
  12 generation timestamps and two snapshot dates. The
  [renderer measurements](2026_12_27_web_renderer_visibility_prd.md#main-thread-cost-by-tab)
  cover each tab with tracing on and off. The
  [Game Boy timing trials](2026_12_27_gameboy_native_clock_prd.md)
  include full LCD replays on three execution paths.

### Test levels after release verification

The [runtime levels](2026_12_27_test_runtime_levels_prd.md) change
test selection and leave the hardware and simulator binaries unchanged.
The six additional Rake checks and two additional Bun checks passed.
The short suites passed 2,251 Ruby and 524 Bun tests. Both sequential
and parallel dry discovery retained every earlier example in full.
The browser command ran only the Game Boy hidden-display scenario in
5.6 seconds when filtered by name. The multi-hour hardware run preceded
the test selection changes.

### Earlier results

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
  and MLIR use the same native graph and clock schedule. The original xv6
  checks covered the scalar and pipelined models, with Verilator and
  Arcilator exercised on the scalar model. The AOT check needed isolation
  to establish which compiled design actually ran.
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
- **Memory images** — Loading a raised RAM with 39 at address one produced
  no initialized word. Two nested ROMs loaded with 42 and 99 shared one
  definition. Instance compilation now captures the hierarchy, preserves
  caller ownership and specializes distinct images. Icarus failed to
  elaborate the generated ROM assignment pattern. The packed constant and
  bitcast pass strict import and Icarus simulation with both enables.
- **Memory widths** — Six new examples failed to load or preserve the
  declared words. JSON now encodes wide values losslessly. The shared native
  model decodes them before building the engine-specific storage. All 63
  memory examples and 19 serialization examples passed. An independent
  sweep checked 8,880 reads across 444 RAM and ROM instances at 37 widths
  from 1 to 512 bits, including negative initial data, writes and resets.
  The interpreter, JIT and compiler agreed through MLIR and runtime JSON.
- **Library parity** — A reset-priority SR latch lost its hold state in
  MLIR. Mixed-width expressions lost high bits, arithmetic flags assumed
  eight bits and full stacks and FIFOs could overwrite data. The fixes
  passed 1,307 focused examples. For each of the three native engines,
  59,392 output comparisons across the 57 library components matched
  through runtime JSON, MLIR, reimported designs, gates and Ruby.
  Independent expectations for all 16 ALU operations and the latch
  matched in Icarus, the interpreter and gates, including reimport.
  The 110,780 checks covered widths 1, 2, 3, 4, 5, 8, 9, 12, 15 and 16.
- **Import stability** — The LLHD loop importer could retry a timed-out
  traversal and overflow the stack. It now propagates cancellation and
  reuses constant patterns and unchanged array elements. Caching patterns
  with variable signal names dropped 21 AO486 resets in a trial run.
  A regression now imports two different reset names in succession. Fresh
  AO486 normalization reproduced the reference core byte for byte. Two
  12,000-cycle runs also reproduced the reference architectural state.
- **Runtime tests** — The interpreter, JIT and compiler passed 49 Rust
  unit tests. All six simulation crates passed `cargo test --locked`.
  The headless runner checks passed 19 native trace and Karateka tests
  and 40 Game Boy tests, including a real Verilator boot comparison.
- **CI diagnostic** — A native probe terminated by a signal could lose its
  error under `RUBYOPT=-W0`. The failure reproduced with warnings disabled.
  All 25 task examples passed after sending the error to standard error.
- **RISC-V shells** — The original AOT tests could load the dynamic
  library and the UART assertion could match the terminal echo. Each
  CPU now builds its own AOT library and verifies that it rejects a
  different design. JIT and AOT boots exceeded the shorter scalar time
  limits on the shared host. All eight tests passed with the existing
  pipeline wall time applied uniformly and the same guest cycle limits.
  Scalar and pipeline each executed the command under JIT, dynamic and
  ahead-of-time compilation. Scalar Verilator and Arcilator also passed.
- **Independent reproduction** — All 79 checks passed on the revised
  branch. They exercised 90 simulator inputs, checked the library inventory
  against the source files and verified the single, library and combined
  CLI outputs (1, 57 and 73 files) with Icarus. The reproduction also
  checked an independently authored MLIR hierarchy, failed compilation
  without the tools, and successful tool-free execution of an existing
  payload and the pure Ruby simulator.
- **SPARC tool selection** — Putting the pinned CIRCT directory before
  system LLVM made two real image builds fail. The included `llvm-mc`
  supports only x86. Two additional checks exposed target selection and
  diagnostic failures, and a fifth caught duplicate probes. The builder
  now assembles one SPARCV9 instruction to select the first capable tool
  for a cold build. All seven focused tests passed. Fresh builds of all
  three benchmark images produced identical boot and program bytes with
  both search orders. Cached images still need no assembler.
- **Unpacked runtime** — A clean gem build outside the checkout compiled
  the packaged IR interpreter with its lock file. A 257-bit ROM worked
  through MLIR and saved JSON. With an empty `PATH`, the saved payload and
  Ruby ALU ran and a new design reported the missing pinned compiler.
- **AO486 timer edge** — During the FreeDOS boot, Verilator first
  differed at the 1.3-million-cycle sample. A cycle replay found that its
  timer requested IRQ 8 one clock early at cycle 1,246,184. The decoder
  probe was reading the next instruction pointer. At cycle 1,000 it read
  `0xE0CC` while the registered pointer was `0xE0C9`. The probe now uses
  the exported registered EIP. All three backends raised the first request
  at cycle 66,537. All nine focused tests passed. From cycle 1,243,400 a
  second replay matched Arcilator and Verilator at every edge for 26,000
  cycles, including 1,389 instruction events and 211 writes. All 640 KiB
  of conventional memory matched at both ends of the interval.
- **Native test discovery** — Under CPU contention the netlist probe timed
  out while reloading the application and 32 examples disappeared. An
  application startup hook reproduced the false negative. A test library
  missing two required symbols also passed the old check. The isolated
  probe now checks all nine bindings, including scalar poke and error
  cleanup. All three installed libraries passed, the incomplete library failed
  and a stalled loader was reaped. All 62 focused checks passed. Both the
  default and slow inventories retained every original example at reduced
  priority. A missing library now leaves a visible prerequisite in RSpec.
- **Combinational feedback** — A whole-chip SPARC64 run exposed a
  dangling TLB operand in the native runtime and an instruction-cache
  cycle in Arcilator. Both Verilog blocks overwrite every slice. The
  emitter now tracks which bits can still depend on the previous word,
  and the importer retains genuine holds nested under other muxes.
  All four new cases failed first, including a shared-node bit hold.
  The rebuild changed only the two affected modules out of 140. The
  staged Wishbone trace, imported Arcilator build and all 431 CIRCT
  code-generation checks passed. A separate sweep matched 8,064 expected
  values across direct MLIR, saved runtime data and three native engines
  for full and partial updates at widths from 2 through 64 bits.
- **Reset guard round trips** — The full AO486 round trip found 26
  register differences in eight modules. Each fresh emission added a
  second selector for the same asynchronous reset. Two new failures
  reproduced the growth for opposite reset polarities. Both keep one
  data enable across two fresh rebuilds, including a nonzero reset
  value. The original whole-tree comparison and all 497 CIRCT and
  native input-format checks passed. The boot model was byte-identical
  to the FreeDOS test input, and a 57-component check agreed on 29,696
  outputs. The web stamp correctly detected the changed Apple II and
  RISC-V hierarchies. Both Verilator and Arcilator binaries were rebuilt.
- **SPARC64 execution** — The native compiler completed Game of Life,
  prime sieve and Mandelbrot with the expected boot handoff, mailbox
  transactions and values. There were no unmapped accesses.
- **Game Boy interrupts** — The VBlank check timed out both in the
  combined run and alone under load. Multi-frame checks now allow a
  minute for the same cycle budgets. The handler write and the resumed
  program's copy are both checked. All 154 SM83 examples finished with
  zero failures and 14 existing pending cases.
- **Reset timing** — A `seq.compreg` rebuilt as asynchronous changed from
  17 to 3 before the rising edge, and the valid `seq.firreg reset sync`
  spelling failed in both readers. Five timing checks failed initially.
  Synchronous and asynchronous controls now survive raising, flattening,
  fresh builds and netlist lowering. A variable synchronous reset uses
  its actual data input. Unsupported variable asynchronous values produce
  a diagnostic. An independent Icarus trace verified reset pulses between
  edges. All 570 focused tests passed, and the six sequential examples
  in the DSL documentation compiled to MLIR and Verilog.
- **Asynchronous pulses** — All three native engines lost a reset that
  was asserted and released between rising edges. The process metadata
  now preserves the asynchronous control and constant target values.
  Native evaluation settles those controls before sampling a clock.
  The generated batch code follows the same schedule. All 34 register
  and reset tests passed, including the active-low 257-bit hierarchy
  and a cascaded reset. The new WebAssembly pulse check returned 165
  with the previous binary when the expected value was 3.
- **Mixed-width execution** — Three wide Game Boy destinations forced
  runtime sampling for all 473 registers. The scheduler also sampled
  inactive domains and released the expression reuse counts prematurely.
  Two regressions failed. Both now pass. The compiler emits 470 scalar
  samples, uses the runtime evaluator on the active wide destinations
  and commits both sets only after sampling. In three consecutive
  2,048-cycle batches with the same boot ROM and game, CPU time fell
  from 30.47 to 2.61 seconds. The PC and opcode matched after each
  batch. These timings exclude cold compilation.
- **Mixed-width verification** — A two-clock trace with a 257-bit
  asynchronous reset matched an independent model on 30,720 outputs.
  This includes all three engines with MLIR, compact JSON and standard
  JSON, plus a separate AOT library loaded from JSON with an empty
  `PATH`. The six locked Rust suites passed, including 52 IR tests.
  The 196 focused native checks passed and the 57-component compiler
  sweep matched all 59,392 outputs.
- **Imported system execution** — The bare Game Boy core did not expose
  the CPU probes used by the headless runner. The new wrapper binds the
  imported modules through `Design.from_mlir` and verifies the assembled
  system without regenerating the original bodies. A direct Arcilator
  comparison matched all 128 staged Verilator samples and the final
  CPU and video snapshot after four million cycles. A separate test
  program drew alternating shades on every row. Both the saved-core
  Arcilator runner and the native compiler completed two frames and
  returned the expected values at all 23,040 pixel positions.
- **Web assets** — The reset and mixed-width changes required a new
  interpreter and five compiler binaries. Two successive builds matched
  across all ten simulators and the stamp. The web check executed each
  bundled simulator, including the pulse that failed on the previous
  interpreter. TypeScript and the 416 web unit tests passed. A schematic
  test tried to reload the default runner during startup. Waiting for
  Apple II initialization and using the same rendering budget for WebGL
  controls and the canvas fixed the failure. The 16 browser scenarios
  that use the standard bundle passed, including xv6 shell input. Two
  optional mruby tests returned early when the assets were missing.
- **Packaging** — An unpacked gem built its own interpreter and ran the
  257-bit memory from both MLIR and a saved payload. With an empty
  `PATH`, the saved payload and pure Ruby ALU ran while a new design
  requested the pinned compiler. The independent review passed its 79
  checks, covering 90 simulator inputs and 1, 57 and 73 exported files.
- **Browser coverage** — Three tests reported success with Chromium
  or mruby missing. Browser startup is now shared and reports a missing
  prerequisite as a skip. With an empty browser directory the result was
  18 skips and zero passes. With Chromium and no mruby, the focused run
  passed the application check and skipped both Ruby checks. After
  `web:mruby` and `web:check`, all 18 scenarios ran and passed, including
  the editor, interactive terminal, keyboard input to xv6 and WebGL
  rendering. A separate build in an archived source tree with empty
  Cargo targets reproduced all ten simulator binaries and the stamp
  byte for byte.
- **System checks** — The 11 SPARC64 runner and correctness checks
  passed, including exact mailbox results for Mandelbrot, Game of Life
  and the prime sieve. Verilator and Arcilator both reached the FreeDOS
  shell, ran `VER` and produced identical screens at 202.1 million cycles.
  The CPU and display checkpoints agreed throughout the run.

### Additional import and runtime checks

- [x] Remove leaked Ruby constants from uppercase DSL temporaries.
  Repeated Game Boy elaboration produced 120 redefinition warnings. A
  focused test reproduced both short and multiline bindings. Raised locals
  referenced via `self.send` now use the DSL binding directly. All 53
  raising and hierarchy tests passed. Regenerating and loading only the
  76 Ruby files removed every warning. The MLIR sent to firtool matched a
  fresh elaboration byte for byte (6,954,161 bytes). Both firtool output
  and simulator Verilog matched the original gameplay build.
- [x] Compare the imported program counter exposed to the terminal with
  the CPU register during data reads and at address zero. Verify the
  display and the fallback for designs without a probe. With the CPU
  register at `$00D3` the Verilator display showed the data address
  `$FF0F` and Arcilator reported the previous fetch at `$00D2`. The
  native runner also ignored an address of zero. All three now use the
  CPU register when present. The terminal accepted game input, mode,
  speed and renderer changes on all three Verilator sources.
- [x] Require fresh Ruby elaboration when the user asks for RHDL
  source in Verilator or Arcilator. Two runner checks first reproduced
  export without the explicit fresh setting. All 103 source and runner
  checks passed. Two further tests found zero confused with the
  `$FF0F` bus address on the handwritten native probes. All 13 program
  counter checks passed with the fallback limited to absent probes.
- [x] Compare the cartridge data bus across staged HDL and raised Ruby
  during Prince of Persia. Confirm that a raised imported board responds
  on the same cycle and releases the data bus between reads. Make the
  short Verilator test exercise the same Ruby-only path as gameplay.
  At 260,932,864 system clocks the raised runner still drove `$0C` while
  both CPU strobes were inactive. The reference drove `$FF`. The raised
  board was using the legacy core’s six-cycle latch. Three new tests
  failed before the changes. All 102 runner and parity checks passed
  after selecting the board interface and removing the intermediate
  file cache and extra export subprocess from the short comparison.
  Replaying the 1.2 million clock stripe program with a cartridge branch
  reproduced the idle-bus fault on the original raised build (`$FE`).
  The staged build passed the same read, release and pixel checks.
  The four-million-clock Verilator and mixed-backend tests both passed.
  The latter included staged and normalized Verilator, staged and
  original-core Arcilator and a native build from Ruby files alone.
- [x] Reproduce the AO486 unsigned vector timeout in CI and locally.
  Job `160788605717` timed out during the C++ build of the test system.
  A local run with the compiler cache disabled took 39.45 seconds and
  passed all four unsigned vectors. Allow this test 120 seconds for
  Verilator and make. Keep the default timeout for the other unit tests.
- [x] Recheck the AO486 headless runner under an isolated build.
  A fresh process rebuilt the Verilator runner for the full interface
  check in 169 seconds. The independent headless contract tests also
  passed for all three execution modes.
- [x] Resolve the Apple II key release and Shift release timeouts.
  The uncached keyboard and the fixed expression cache used by the Apple
  II Ruby runner gave identical keyboard output and internal keyboard
  and PS/2 signals across 7,222 clock edges. CPU time went from 13.74 to
  3.72 seconds. The fixture uses that same cache and checks the pressed
  bit and the exact codes for Shift+2, 2 and Ctrl+A. The two release
  examples passed in 1.42 and 1.65 seconds, with all 26 tests green.

### Handwritten CPU and display checks

- [x] Exercise firmware outside the synthetic instruction harness.
  The handwritten board ran the original DMG boot ROM for 19 million
  dots, retained the boot mapping at 18 million, then unmapped the ROM
  and halted in the test cartridge at `$0153` with `A=$42`. This check
  and the short instruction programs use separate reset images.
- [x] Check decimal adjustment across every accumulator and flag value.
  An independent instruction sweep caught `DAA` changing carry after a
  subtraction with `A=$02` and `F=$E0`. An exhaustive bus test failed
  first at `A=$00` and `F=$60`. It now passes all 4,096 inputs through
  `POP AF` and `DAA` on the compiled SM83, along with both original
  addition and subtraction tests on the full board.
- [x] Recheck the 498 ordinary and prefixed opcodes over 48 register
  and memory states per opcode. Check HALT, STOP and undefined
  instructions separately with the checked-in bus regressions. Each
  of 23,904 deterministic states agreed with PyBoy 2.9.1 on registers,
  flags, PC, SP, writes and cycle count after the DAA correction.
- [x] Check all 17 gameplay frames on the native compiler as well as
  the three Verilator builds. The native runner initially exposed only
  four LCD and boot signals on the handwritten board. It now supplies
  the CPU register and video probes used during gameplay. All six
  native runner checks passed. The strict raised and staged Verilator
  replays agreed on all 17 rows of screen digests, clock counts, frame
  numbers, LY and PC. Both handwritten runners matched the images
  at the same DMG dots, ending at dot 101,082,272 in the lower chamber.
  A separate cold native replay after the T3 read correction matched
  all 17 handwritten Verilator checkpoints on every field, including
  frame 1,424, LY 148 and PC `$3334` on the final screen.
  The [gameplay report](2026_12_26_gameboy_import_gameplay_prd.md)
  covers the additional VBlank samples and timing differences.
- [x] Rebuild and test the native libraries. All six cargo test commands
  passed, with 55 Rust tests and no ignored or failing tests.
- [x] Update and recheck the web binaries. With the new Game Boy and
  SPARC64 code, `web:verify` rejected the previous checked-in artifacts.
  Regeneration and `web:check` verified all 12 simulators and the
  Game Boy assets. A fresh build from an archive of `6bdbfb93` reproduced
  the 12 module hashes and the build stamp byte for byte. All 457 Bun
  unit tests and 21 Chromium integration tests passed locally. The
  [web runner report](2026_12_27_gameboy_web_runner_prd.md) includes
  the toolchain, delivery checks and browser coverage.

### Sequential suite watchdog

- [x] Reproduce the premature stop in the sequential runner. While the
  per-example checks were still making progress, the 600-second file
  limit stopped the AO486 boot suite and the 3,600-second group limit
  stopped the SPARC64 imports. The summary showed only signals 15 and 9.
  Two new tests failed first. The watchdog now observes each example
  over a private pipe and reports the exhausted budget on timeout.
  It still honors an explicit absolute process limit. All 84 Rakefile
  checks and all nine netlist loader checks passed in fresh subprocesses.
- [x] Repeat both long groups with the watchdog enabled and check the
  completed example list against discovery. The sequential run finished
  all 31 AO486 IR boot examples and all 486 SPARC64 unit import examples.
  The nine AO486 runner interface and 26 Apple II keyboard examples also
  passed. Across 375 processes the runner completed 6,066 examples with
  no failures, pending examples or crashed files. Adding the new AO486
  memory regression in its own process accounted for all 6,067 default
  examples by file and full name, with no missing or duplicate runs.

### Native netlist failures

- [x] Distinguish missing libraries from errors building a CPU netlist.
  A timeout during MOS6502 compilation was reported as a missing compiler.
  Three focused examples reproduced the masked error, cancelled automatic
  selection falling through to JIT, and the failure to close a rejected
  compiler. All nine loader checks now pass, including automatic fallback,
  failed initialization of every backend and a missing library.
- [x] Exercise MOS6502 netlist CLI defaults, speed overrides and execution
  on interpreter, JIT and compiler. Use the default compiled task for the
  24-cycle comparison with Ruby so the same CPU is built once. The cold
  compilation and program took 164 seconds under concurrent system tests.
  All 41 runner examples passed with a 240-second budget for that build.

### Sequential sampling in the Ruby reference model

- [x] Reproduce the Game Boy object fetch at dot 97. The parent missed
  a write when its child advanced first. In a smaller hierarchy both
  cached and uncached Ruby execution failed the same eight-signal trace.
  Sample the root and its descendants before committing any changes.
  Registers and synchronous RAM now share edge detection and see the
  previous word when reading and writing the same address on one edge.
  The interpreter and compiler reproduced the trace from fresh MLIR.
- [x] Keep custom storage working. The first change treated a RISC-V
  register file's synthesis declaration as its Ruby storage, causing a
  read of an uninitialized memory array. Only RAM initialized by the DSL
  joins the memory scheduler. A nested register file now shows the same
  value in the CPU and debugger after both paths write it.
- [x] Decode memory enables before an edge even in a standalone component.
  Two checks returned zero instead of 42 when the write enable, data and
  clock changed together. Both variants now pass with and without a
  registered output. All 328 focused register, memory, behavior and
  scheduling examples passed.
- [x] Run the complete Ruby and native regression suites after these
  changes. Keep a separate regression for a cold Game Boy compile. The
  VCD group spent its first ten-second trace assertion compiling the
  board, and the same happened when running an individual CPU example.
  The shared context now compiles the board before the individual trace
  checks. Each example creates and closes its own simulator. All 22 VCD
  examples passed from an empty compilation cache.

### AO486 raised sources

- [x] Check that the AO486 native runner regenerates its input after
  raising. The first regression preserved a source-only SSA name. A
  full-chip trace of the source map found all 55 modules reusing saved
  input. Forcing fresh elaboration generated all 55 modules. A raw
  rebuild grew the input from 1,385,816 to 4,032,852 bytes and the native
  compiler's Rust output from 2,552,557 to 4,860,350 bytes.
- [x] Eliminate the repeated address and decode expressions introduced by
  elaboration. Test the exact input to the optimizer and reject an invalid
  optimization. Three checks passed after running the pinned CIRCT
  canonicalization and CSE passes. The first pass pair reduced the IR to
  21,435 lines. The second reduced that to 21,416 lines of
  assembly. At this stage the compiler input was 1,194,750 bytes.
  Two 12,000-cycle runs matched the CPU and screen checkpoints. The previous
  source-backed design and the unoptimized fresh design also reproduced
  the same six checkpoints twice. All 31 native boot smoke tests passed.
- [x] Check portability of the shared memory primitive. In CI, Verilator
  5.020 rejected a slice directly on a function call. A real asymmetric
  port test failed in Icarus too. Keep the entire forwarded word until
  selecting the low bits for port A. The four memory and source parity
  tests passed under both Verilator 5.020 and 5.032. The current
  55-module, 1,195,073-byte native compiler input was unchanged.
- [x] Recheck the full CPU on the current CLI and real guest programs.
  The three DOS 6.22 boots through Verilator, Arcilator and the native
  compiler produced the same 897-byte screen and active drive prompt.
  Each command exited successfully with empty standard error. The three
  [FreeDOS runs](2026_03_09_ao486_cpu_top_dos_runner_prd.md) reached the
  prompt, ran `VER` and returned to the prompt. Through 202.1 million
  cycles, all 2,021 samples agreed after accounting for the independently
  verified CMOS clock seed. All three final screen images matched exactly.

### SPARC64 raised sources

- [x] Require fresh hierarchy generation for normalized SPARC64 MLIR.
  The focused test reproduced an export that supplied the original MLIR
  as an optional source. It now passes with `fresh: true`. An independent
  rebuild from only the 490 generated Ruby files matched all 11,804,486
  bytes of the existing normalized MLIR. The raw artifact is a separate
  5,134,954-byte reference.
- [x] Rebuild S1 from only the raised Ruby files. Check that the MLIR
  selected for Arcilator and the MLIR handed to firtool by the Verilator
  runner match this hierarchy. Use separate staged Verilog runs to check
  boot handoff, acknowledged Wishbone traffic and mailbox results.
  The first real test regenerated the 490-module design and verified
  the actual Arcilator and firtool inputs. The ten source normalization
  checks passed too. After the explicit-top fix, a separate import
  reproduced all 490 sources and both runtime payloads. The Ruby-only
  rebuild matched the prior normalized MLIR, 2,966,901-byte Verilog
  output and 84,633,940-byte native payload byte for byte. All eight
  dual-core tests completed successfully.
- [x] Reject silent fallback from raised to raw SPARC64 MLIR. Four
  focused checks first failed on raw-only trees, aliases of the raw
  file, a stale report and export without fresh elaboration. All five
  source-selection checks now pass. The Verilator path exports a
  freshly elaborated `Design`. The Arcilator path requires the normalized
  artifact and rejects an alias to the raw file.
- [x] Trace the SPARC64 native runtime to its source. The default
  47,643,028-byte payload comes from the original CIRCT import. An
  isolated Ruby rebuild produced a different 84,633,940-byte payload.
  The two paths therefore need separate simulation coverage.
- [x] Compare the independently raised native run against staged
  Verilog on the dual-core guest and check subsequent single-core runs.
  On December 27, the native compiler rebuilt the CPU from the 490
  raised Ruby modules alone. It matched staged W1 Verilator on all
  11,620 acknowledged Wishbone transfers, including cycle, operation,
  address, byte enables and data. The two cores returned 1,027 for
  the sum of squares after 3,663 cycles. The next three programs
  parked the second core and returned 160 for the prime sieve,
  65,520 for Mandelbrot and 2 for Game of Life. All four programs
  finished without a fault or timeout. Three imports produced identical
  Ruby files, raw and normalized MLIR and runtime JSON. The separate
  Ruby-only export matched the normalized MLIR byte for byte.
- [x] Repeat the import, runner, integration and new multicore tests.
  The first pass covered 628 distinct SPARC64 examples, including 507
  import, 84 runner and 37 integration tests.
  Eight tests exercise the opt-in dual-core path. The four variants
  of the ordinary 489-module W1 optimization matrix imported and raised
  the staged design, exported MLIR and compiled it with both backends.
  All four native compilations reported MLIR as the effective input.
  This first pass allowed imported operations to be reused. The separate
  490-module fast-boot tests above require Ruby-only elaboration.
- [x] Check the four matrix exports with operation reuse disabled.
  Compare the generated hierarchy and optimized output, then verify
  the backend inputs if the stronger check changes any of them.
  A small imported design consulted its cached operations even when
  the exporter had no source file. The matrix and both StackProf runs
  now force fresh elaboration. The regression test checks the actual
  cache access. Deliberately incomplete reports originally passed
  without a variant, a backend or an LLVM output. The matrix now
  rejects all three. Both profile tests also reject export exceptions
  while allowing an intentional sampling timeout.
  The two profiles finished without a timeout. The matrix and the new
  cache regression passed on December 27. All four runs matched the
  independently recorded import, fresh export and optimized MLIR hashes.
  Arcilator emitted four nonempty LLVM files and the expected eleven
  top-level ports. The native compiler accepted MLIR in each case.
  Starting all four native models with the same images gave identical
  port samples and 638 full-width Wishbone writes in 2,048 cycles.
  These checks cover ordinary reset and initialization. The separate
  fast-boot tests above run the guest programs.
- [x] Eliminate repeated signal setup across sequential blocks. The
  first flattened W1 top has 5,519 blocks and 15,146 ports and signals.
  It allocated 83,590,774 proxies before lowering the assignments.
  Reproduce the cost on a small circuit. Resolve definitions once per
  elaboration, preserve per-block writes, locals and parameter widths,
  and check all four real exports before and after CIRCT optimization.
  A 24-block regression counted 24 signal table builds and 576 output
  proxies. It now sees one table and 24 proxies. All 289 focused
  examples passed. The first flattened export fell from over 350 CPU
  seconds to 30.55 seconds. The other flattened variant took 31.60
  seconds. All four fresh MLIR exports and all four optimized files
  matched their pre-change counterparts byte for byte. The 55-module
  AO486 comparison also reproduced the exact 1,195,073 bytes supplied
  to the native compiler for the FreeDOS run.

### Release checks from the documented entry points

- [x] Test a clean install with the packaged Cargo manifests. The
  MOS6502 lockfile was in an old directory. A clean checkout failed
  `cargo metadata --locked`, while the normal build silently created
  a new lock. The gem now ships a matching lockfile beside each of the
  seven manifests. Both native build entry points reject a missing lock.
  All seven dependency graphs resolved offline. The 30 packaging and
  native task tests passed after reproducing three failures. The rebuilt
  MOS6502 library was byte-identical to the original.
- [x] Check the public package versions against the GitHub Advisory
  Database. The original Ruby lockfile matched high severity advisories
  for ERB, JSON, MCP and Addressable. Update ERB within 6.0 and JSON
  within 2.x. The RuboCop update removes the MCP dependency and its
  Addressable dependency chain. Repeating the advisory check on
  December 27 found no matches for the public RubyGems, Cargo and npm
  versions in the candidate locks. Verify the actual loaded Ruby
  libraries as well as the lock. A relocated local Ruby installation
  previously loaded its standard library ahead of Bundler.
- [x] Run a clocked circuit in the browser terminal. Loading RHDL
  succeeded, but executing the first sequential declaration raised an
  error in mruby. The embedded runtime evaluates keyword defaults
  differently, omits regular expressions and integer bit length, and
  calls `inherited` after a `Class.new` block. The DSL now resolves reset
  polarity in the constructor and retains declarations from the block.
  The browser shim supplies integer bit length on this runtime. The
  rebuilt terminal and editor passed in Chromium. Both Ruby and mruby
  returned 7, 42, 19, 66 and 7 on five edges with reset, priority and
  case selection. All 945 focused examples passed in the isolated
  checkout. All 12 browser design files matched the original bytes.
  Fresh elaboration also reproduced the complete 76-module Game Boy
  MLIR and the 55-module AO486 input used for the FreeDOS run.
  All four ordinary SPARC64 variants matched the corresponding original
  and optimized fresh MLIR files byte for byte.
- [x] Exercise a combinational child inside a Ruby hierarchy in Chromium.
  The browser previously failed on regular expressions in the child
  module name, identity hashes and thread-local expression storage.
  Derive module names without a regular expression in mruby and use
  one pool in each single-threaded worker. All 335,923 short names in
  the comparison matched the Ruby spelling. Inputs 199 and 3 passed
  through a bundle, a wire and a child XOR gate and produced 200 and
  12 in both Ruby implementations.
- [x] Execute an edited program in Vim. A long command exceeded the
  1,022-byte console limit. Sending the command and the source separately
  exposed another problem. Saving the virtual file never sent its
  contents back to the editor. The Execute button ran the startup
  example even after the source had changed. Verify a long UTF-8 file,
  an unsaved edit, Ruby interpolation and a failed export.
  The new browser test ran a 10,627-byte buffer and then executed a
  change made from the keyboard. It returned `"bits=8"` and 22. A separate
  run with a single 10 KB line spent 8.1 seconds processing pending keys
  in Vim's Ruby indentation mode. Allow up to 15 seconds for the write
  and keep the separate 3.5-second limit on exporting the saved file.
  The long line now passes too. A rejected export and a missing response
  both reported errors without running stale code. The next edit worked.
- [x] Make the Game Boy timing conditions visible in the benchmark.
  It previously accepted a run with tracing enabled and no indication
  of that setting. It now measures the trace counters outside the timed
  interval. A deliberately traced run failed the new check with 3,243
  changes. With tracing off the same 36 frames recorded no changes and
  matched all 37 boundaries on all three replay paths. Use the separate
  six-tab benchmark to measure the cost of enabling tracing.
- [x] Record unavailable hardware. The pinned Arcilator build lacks
  the optional ArcToGPU lowering flag, as confirmed by
  `bundle exec rake deps:check_gpu`. The 8-bit CPU tests verified the
  compiled store and the diagnostic for an unsupported GPU backend.
  Actual GPU execution remains unverified on this machine.

- [x] Verify parallel runtime balancing. The installed `parallel_tests`
  rejects the `--record-runtime` option used by `pspec:prepare`.
  Exercise both preparation and balanced execution on a small suite,
  then repeat the full opt-in run with per-file timings.
  The two-worker check now records both files and reuses their timings.
  All 85 Rake interface tests passed. A separate failing preparation
  retained the previous timing file. The final two-worker run used
  measured weights for all 634 spec files with no missing entries.
- [x] Check sequential selection with the shared expression cache.
  An isolated clocked case and a priority chain rejected the extra cache
  argument when generating MLIR. The Ruby evaluator also rejected both
  expression types. Exercise grouped labels, overlapping conditions,
  nested selection and a missing default in Ruby and verified MLIR.
  The two new cases and 215 related checks passed. A separate circuit
  matched all 256 selector values and eight additional feedback edges
  in Ruby and the native interpreter, JIT and compiler.

- [x] Check runner startup and the complete browser suite. After the
  terminal test caught an enabled button with no handler, the startup
  fix passed all 14 required Chromium checks in
  [CI on `c26a619a`](https://github.com/skryl/rhdl/actions/runs/52081874589).
  All 6,084 default Ruby examples, 55 Rust tests and 510 Bun tests
  also passed. A local run at `337cbc9b` passed all 30 Chromium cases
  across 21 files, including the two xv6 shell boots. All 107 opt-in
  library examples passed on a fresh run with the exact names and
  occurrence counts from discovery.

- [x] Verify the updated web worker and Game Boy builds with the compiler
  changes. [CI on `106e086b`](https://github.com/skryl/rhdl/actions/runs/52077223417)
  passed 6,084 Ruby examples across four shards, all 55 Rust tests, 501 Bun
  tests and 12 Chromium cases. It also verified all 12 simulator binaries
  against the freshly generated designs. A local file-by-file run and
  focused additions covered all 6,084 names and occurrence counts in
  the updated default suite at `77fd5088`. None were pending or missing.
- [x] Build the gem from `314b4db0` and compare the unpacked content with
  all 647 tracked release paths, including 13 symlinks and 25 guides.
  A newly built interpreter read the 257-bit ROM from MLIR. The saved
  runtime payload and the Ruby ALU worked with an empty tool path.
  Compiling a new design reported the missing CIRCT tools. Restoring
  the tools also verified Verilog export and execution in Icarus.
- [x] Restore the full Game Boy firmware and frame checks. The test
  originally counted nominal clock periods during LCD shutdown. At
  7,022,400 dots the engines reported 96 displayed frames. At 70,224,000
  dots the compiler and Verilator reported 984. Preserving the original
  sample points and continuing through the requested display counts gave
  matching results through 100 and 1,000 frames. The four previously
  failing checks passed under their original example names. See the
  [Game Boy replay report](2026_12_26_gameboy_import_gameplay_prd.md).
- [x] Verify the AO486 Arcilator flags after importing the unpatched CPU.
  The standalone test invoked Arcilator without the runner's reset mode.
  The test now confirms the asynchronous reset in the imported design,
  compiles with the runner's flags and checks the generated LLVM and
  clock and reset ports. Both BIOS reset tests also passed.
- [x] Verify the complete default suite on a clean CI runner. The first
  run found that the locked Playwright version lacked a Chromium shell
  on Ubuntu 26.04. Ubuntu 24.04 provided a supported browser and exposed
  the older Verilator parsing failure described above. After both fixes,
  [CI on `399e9c81`](https://github.com/skryl/rhdl/actions/runs/52056288562)
  passed all 6,067 Ruby examples with no failures or pending tests.
  All 55 Rust tests, 457 Bun tests and three Game Boy Chromium tests
  passed. CI also verified the web simulator package and its inputs.
- [x] Compare local default discovery at `832105cf` with the recorded
  results by file and full example name, including duplicate counts.
  The 375-process serial run completed 6,066 examples. The later AO486
  memory and Game Boy probe tests both passed separately. This covered
  all 6,068 default examples with zero failures, omissions or pending
  tests. A fresh gem build passed the unpacked interpreter, 257-bit
  memory, pure Ruby and missing-tool checks at the same revision.

- [x] Respect the explicitly selected top in native MLIR execution.
  A package with roots `First` and `Other` returned 73 from the CIRCT
  payload but 0 from MLIR. Selecting a module also instantiated by its
  parent returned 99 from the payload and 42 from MLIR. A location
  on a constant also prevented the native parser reading its width.
  `Design` now preserves the original verified package and fingerprint.
  For simulation it retains the selected hierarchy, including generated
  wrappers, and uses CIRCT's default printer to omit operation locations
  when needed. It verifies changed assembly. Six regression tests passed
  with the intended 73 and 99 results, exact selected source ranges and
  an unchanged whole-package path. The 261 design, import, input-format
  and hierarchy checks passed. A separate exhaustive check produced
  12,288 matching outputs for four selectable tops, all 256 byte inputs,
  both input formats, three native engines and two source variants with
  and without operation locations.
- [x] Compare combinational and clocked mux conditions on every export
  path. With a two-bit selector of 2 and data of 9, Ruby and native
  execution from the design and JSON produced 9. The MLIR runtime,
  gate netlist and firtool Verilog simulated by Icarus instead produced
  0 on the wire and retained 1 in the register. The typed mux now
  compares a wider selector with zero before lowering. One-bit controls
  remain unchanged, including the explicit memory write enable. All
  130 design, assignment, memory and reset checks passed. A separate
  comparison of 2-, 17-, 65- and 129-bit selectors agreed in Ruby and
  all three native engines using the design, JSON and MLIR. All five
  browser runtime payloads and three hardware hierarchies retained
  their SHA-256 digests.
- [x] Preserve explicit one-bit memory enables. A read with a two-bit
  enable of 2 returned 9 from both native read ports. Ruby and firtool
  instead returned 0 on the asynchronous port and held 1 on the
  synchronous port. An asynchronous port also treated a nested enable
  expression as a signal name. Both regressions failed before the fix.
  All memory ports now lower the same expression, extracting bit zero
  from wider operands. The 293 focused checks passed. The interpreter,
  JIT and compiler agreed with Ruby for the design, JSON and MLIR in
  both cases. Rebuilding the five web inputs and three web hierarchies
  preserved their hashes. The 55-module AO486 compiler input and
  490-module SPARC64 MLIR and Verilog were byte-identical. Elaborating
  just the 76 Game Boy Ruby files also reproduced the 6,954,161-byte
  MLIR and every byte of Verilog used by the gameplay replay.
- [x] Reproduce failure to round-trip the library counter. The pinned
  Verilog frontend returned a one-shot LLHD process whose only result
  enabled a constant drive. Strict import rejected the drive even though
  it duplicated the flip-flop's asynchronous reset. Resolve both drive
  operands and check the actual storage after parsing the whole module.
  Keep the register preset separate. Tests reject a different signal,
  a different value and a synchronous reset. All 181 focused package,
  import, cleanup, reset, preset and raising examples passed.
- [x] Run the CLI export and strict import in the
  [counter example](../docs/circt.md#round-trip-a-counter). A separate
  process loaded only the generated Ruby file and checked
  `source_map == { "my_counter" => :generated }`. Across 1,024 clock
  transitions the original and raised Ruby counters, the saved runtime
  JSON and the fresh design agreed on count, terminal count and zero.
- [x] Check gem requirements against the native ABI. The gem had
  advertised Ruby 2.6 even though the netlist clock check uses
  `Array#intersect?`. On Ruby 3.1.2, the bundled Fiddle 1.1.0 failed
  while loading `TYPE_UINT`. With Fiddle 1.1.1 all 408 tested library
  and example Ruby files parsed, and a register produced identical
  results in the netlist and native interpreter. The changelog URL
  also now points to the repository's default branch.
- [x] Check the default Apple II launcher. The old command forwarded
  `-m hdl` to a runner that rejected that mode. The six new forwarding
  tests and the complete 52-example task suite passed. The actual
  `--demo` command reached a rendered frame, then exited on Ctrl+C.
- [x] Correct the imported Game Boy CPU data probe. With both staged
  Verilog and the saved CIRCT core, Arcilator reported the previous
  opcode `0x18` at cycle 39,996 while the CPU read `0xfe` at `0x0101`.
  A single `arc.tap` in the simulation copy exposes the live `DI` wire.
  The original MLIR remained byte-identical. The 113 focused runner and
  capture checks passed. Both initially failing examples passed with a
  fresh import across all six paths, including the cartridge and idle
  reads, frame count and all 23,040 pixels after 1,200,000 cycles.
  At `832105cf` a separate four-million-cycle replay passed all ten
  pairwise comparisons of staged and normalized Verilator, staged and
  saved-core Arcilator and freshly raised native execution. Each pair
  matched on 128 boot samples, final CPU state and video.
- [x] Verify the batched LCD test on all three native Game Boy engines.
  The original program set the palette but left the LCD off and failed
  on each backend. The updated program enables the LCD and checks the
  first pixel during scanout and all 160 pixels after the row finishes.
- [x] Compare full-chip AO486 inputs in alternating execution order.
  The current optimized Ruby rebuild and the older source-backed model
  agreed at 120 checkpoints across 240,000 clocks. Their aggregate speeds
  were 3,193 and 2,581 clocks per CPU second respectively.

## Cost of verification and execution

Compared `002c650` with `e44670f7` on Linux x86-64, Ruby 3.3.9 and
Rust 1.101.0, using the same Cargo dependencies for both. Each design
ran in 12 pairs of fresh Ruby processes with alternating order, a fresh
temporary directory per process and the same CPU affinity. Other tests
shared the host. Values are medians in milliseconds except peak resident
memory of the Ruby process in MiB. The compiler subprocess is excluded
from that memory figure.

| Design | Revision | Cold export | Warm export | First native load | Cached load | 100k ticks | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Counter | Before | 14.5 | 2.50 | 285.7 | 0.68 | 65.3 | 35.3 |
| Counter | After | 577.5 | 2.54 | 233.7 | 0.68 | 2.2 | 34.2 |
| 8-bit CPU | Before | 215.6 | 205.1 | 638.2 | 13.86 | 908.4 | 41.2 |
| 8-bit CPU | After | 802.6 | 84.1 | 756.2 | 11.08 | 24.2 | 39.4 |
| MOS6502 | Before | 1,073.1 | 1,013.2 | 3,621.9 | 109.33 | 297.9 | 67.1 |
| MOS6502 | After | 1,885.9 | 594.0 | 4,040.8 | 79.18 | 107.7 | 66.7 |

Export calls `to_mlir_hierarchy` and
`IR.sim_json(klass.to_flat_circt_nodes, backend: :compiler)`.
Each process checked deterministic output over five warm exports.
The first load used `IR::Simulator.new` with the JSON and compiler backend.
Three more loads reused the compiled library. The tick benchmark resets
before each of five batches of 100,000 ticks. These figures measure
synthetic stepping. The system checks above cover boot behavior.

| Design | MLIR bytes before | MLIR bytes after | JSON bytes before | JSON bytes after |
| --- | ---: | ---: | ---: | ---: |
| Counter | 1,503 | 1,352 | 2,494 | 2,561 |
| 8-bit CPU | 67,857 | 57,969 | 93,067 | 82,272 |
| MOS6502 | 497,807 | 495,626 | 510,073 | 513,395 |

### Investigating regressions above 10%

- **Cold export** took longer on all three examples. For Counter, 24
  trials with the same tools gave medians of 215 ms for the version
  check and 203 ms for verification and bytecode emission. The pinned
  tool and verified content are cached within a process. Reuse the
  verified `Design` across consumers to avoid rebuilding the hierarchy.
  Counter's warm time was essentially unchanged. The other two warm
  exports were 59% and 41% faster.
- **First native load** rose by 18% for the 8-bit CPU and 12% for
  MOS6502 in the first series. A second set of 12 fresh pairs measured
  both elapsed time and CPU time, including child processes. The
  8-bit CPU took 507 and 518 ms elapsed, with 409 and 404 ms of total
  CPU time. MOS6502 took 3,520 and 3,222 ms elapsed, with 2,692 and
  2,564 ms of total CPU time. Neither increase repeated.
- **Generated code** was compiled separately with identical flags in
  40 alternating pairs per design. Median Rust compiler CPU time was
  132 and 136 ms for Counter, 379 and 404 ms for the 8-bit CPU and
  2,435 and 2,453 ms for MOS6502. All were within 7%. The measured
  stepping gains support keeping the optimized compilation settings.
