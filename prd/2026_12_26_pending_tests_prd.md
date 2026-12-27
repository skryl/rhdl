# Review and execute the pending hardware examples

**Status** Completed 2026-12-27

## Context

The default run on 26 December reported 90 pending examples. Of those, 89
handwritten Game Boy examples unconditionally called `pending` and `fail`.
Each described a feature without an executable stimulus or oracle.
The other example requires ArcToGPU. Its toolchain is optional and the
standard pin lacks the lowering flag. The imported Game Boy has independent
tests and cannot serve as a substitute for running the handwritten design.

## Goals and non-goals

Turn each current hardware requirement into a test with observable results.
Fix implementation errors exposed by those tests. Keep reference design
sources untouched. Preserve explicit hardware parity on equipped hosts,
with a real check for the unsupported case elsewhere. No placeholder can
disappear without a reason and retained coverage. This effort does not
claim exhaustive hardware fidelity or install a custom GPU toolchain.

## Phases and exit criteria

- [x] **ArcToGPU (1).** Reproduce the skipped program and missing
  capability. Run the compiler result check on every host. Verify actual
  startup rejection on an unsupported toolchain and retain real GPU parity
  on supported hosts. An explicit request without support must fail.
- [x] **Timer (2).** Reproduce TIMA edge errors on DIV and TAC writes,
  including transitions that should not tick. Verify register behavior
  across single-step clock enables and the existing ROM tests.
- [x] **Speed control (14).** Exercise phase, pause and host stepping
  on the handwritten controller. Exercise timed fast-forward and RAM
  refresh on the separate hardware controller. Check whether either
  controller supports the original savestate contract.
- [x] **MBC3 (22).** Exercise RAM and RTC access, output enables,
  timestamps, snapshots and backup restore with deterministic time inputs.
  Require edge, rollover, disabled and halt cases.
- [x] **CPU (14).** Drive short programs at the CPU bus, count machine
  cycles, supply interrupt lines and verify observable register, stack
  and bus effects. Exercise all requested opcodes and state transitions.
- [x] **PPU (24).** Drive tile, sprite, palette, STAT and window fixtures.
  Check graphics output and line timing, including a full 160-pixel row.
- [x] **Sequential hierarchy.** A sprite fetch advances one dot early in
  pure Ruby. Reproduce with parent and child registers, nested RAM and
  independently clocked read and write ports. Compare each edge against
  freshly generated MLIR in the interpreter and compiler. Keep flattened
  logic and directly simulated registers on their existing paths.
- [x] **APU (13).** Exercise per-channel timing, frame clock, output
  controls and PCM registers with deterministic waveforms. The APU
  work is tracked in [its own plan](2026_12_26_gameboy_apu_prd.md).
- [x] **Divider integration.** Clock the production board at one CPU
  enable per eight system clocks. Confirm that STAT and serial requests
  survive to the next enable and serial input changes are sampled.
- [x] **LCD startup and timing.** Compare the initial mode, bus and
  palette transitions to the reference Verilog. Check the last visible
  pixel, OAM and HBlank interrupts, a full frame and reads bracketing the
  short LY 153 pulse from a cartridge.
- [x] **Compiled board reuse.** Under CPU contention repeated elaboration
  consumed short instruction tests' time limits. Load one immutable payload
  per group, without sharing simulator state. Reject ambiguous source
  selectors, check the runner without CIRCT on `PATH` and verify the four
  link guests' exact accumulator and HALT state.
- [x] **Runner setup.** Confirm the CLI selects each requested backend
  and clean up every runner. Verify that a cold headless compile and
  the standalone interface check have enough time to finish.
- [x] **PPU setup.** Use the same immutable CIRCT payload for independent
  scenarios, retain direct MLIR input for the full row and frame scans,
  and record the video pins on every dot before the rising clock edge.
- [x] **Web reset regression.** The Game Boy browser work uses the
  native runner reset. Verify debugger RAM, LCD and bank selection are
  cleared on reset while cartridge and boot images survive on all
  three native engines. This is part of the [web runner plan](2026_12_27_gameboy_web_runner_prd.md).
- [x] **Regression.** Run the affected specs, then all handwritten Game Boy
  examples and the 8-bit capability tests. Recheck generated CIRCT and
  system integration. Record unavailable hardware and command lines.
- [x] **Apple II CLI.** Reproduce the rejection of `-m hdl` in the
  default example. Exercise the real top-level parser and check what it
  forwards to the standalone runner, including the legacy `hdl` alias.
  Verify Ruby startup and the IR and Arcilator mode names.
- [x] **Merge documentation.** Check the general guides against the CLI
  help and the CIRCT API. Exercise the README examples, including
  compilation, pure Ruby execution and loading a saved payload without
  the tools. Check local Markdown links.

## Acceptance criteria

Every former pending example has meaningful executable coverage or a
documented reason for consolidation. No assertion relies on an unconditional
failure, a tautology or a skipped implementation. Preserve existing board
clients. Record the failing observation before each fix and the test result
after the fix.

## Risks and mitigations

Changing the handheld clock, timer or CPU can affect all ROM-level timing.
Check component waveforms before full-system execution, exercise the
simulator compiled through CIRCT and compare against independent expected
vectors. Tests that use a real GPU must clearly distinguish absence of
the required hardware and tools from successful GPU parity.

## Disposition of the 90 pending examples

The Game Boy numbers follow `git grep -h '^[[:space:]]*pending ' 2a7a6cdd -- spec/examples/gameboy/hdl` in file order. The gated 8-bit CPU test is number 90.
The totals count original requirements. One scenario can check several
signals and one requirement can have several tests.

| Original cases | Count | Executable coverage or retirement |
| --- | ---: | --- |
| 1–3 | 3 | APU length, sweep and envelope at frame step boundaries |
| 4–6 | 3 | Channel trigger delays with and without a clock enable |
| 7–9 | 3 | Live envelope writes, length enable and first wave sample |
| 10–13 | 4 | DAC decay at 101 enabled clocks, pop removal, PCM12 and PCM34. See [APU evidence](2026_12_26_gameboy_apu_prd.md) |
| 14 | 1 | Conditional JP timing on the board in `cpu/sm83_spec.rb` |
| 15–17 | 3 | CALL and RET taken and untaken, 245 base plus 256 CB timing checks in `cpu/sm83_bus_spec.rb` |
| 18–20 | 3 | Immediate DI, delayed EI and interrupt entry during HALT. DI cancels a pending EI |
| 21–22 | 2 | Cartridge handlers at 0x00 and 0x38 and bus writes for all eight RST vectors |
| 23 | 1 | `clock_enable_spec.rb` checks DMG joypad wake and CGB KEY1 speed switching |
| 24–26 | 3 | HALT bug, all eleven illegal opcodes and 64 CB rotates and shifts including memory operands |
| 27 | 1 | Retired CPU save bus claim. The handwritten top ties off state transfer and SM83 lacks T80's transport. The bus test checks actual debug state and mid-instruction hold and resume |
| 28–32 | 5 | `mappers/mbc3_spec.rb` drives the host time toggle and checks timestamp, saved time and RTC presence |
| 33–38 | 6 | Backup address, data, write strobes, restore, catch-up and elapsed-second counting |
| 39–44 | 6 | RTC register and control reads, disabled and selected RAM, cart output enables |
| 45–49 | 5 | Mapper state restore and export, mapper enable and disabled writes |
| 50–54 | 5 | `ppu/video_pipeline_spec.rb` checks background and object pixel shifts, stalls and both object flips |
| 55–59 | 5 | Bank 1 attributes, horizontal and vertical tile flips, bank and palette selects |
| 60–61 | 2 | Background and object priority including FF6C |
| 62–64 | 3 | WX 166 carry, WX 0 with SCX 7 and independent window line progression |
| 65–67 | 3 | Shared STAT edge, interrupt blocking and the final DMG mode transition |
| 68–70 | 3 | Both CGB palette memories, auto-increment, index wrap and mode 3 lockout |
| 71–73 | 3 | Mode 3 duration under object, window and fine-scroll delays |
| 74 | 1 | `speedcontrol_spec.rb` checks the host divider including every pause and release phase |
| 75–86 | 12 | `import/unit/speedcontrol_spec.rb` drives the physical six-state scheduler through pause, fast-forward, DMA, RAM busy and refresh phases |
| 87 | 1 | Retired speed-control save bus claim. Neither speed controller has such ports. The handwritten test checks the supported reset and pause interaction |
| 88–89 | 2 | `timer_spec.rb` checks DIV and TAC writes at high and low selected taps |
| 90 | 1 | `8bit/hdl/cpu/arcilator_gpu_parity_spec.rb` retains actual GPU comparison when available, checks compiler state always and reports unsupported hardware explicitly |
| **Total** | **90** | **87 Game Boy requirements exercised, two unsupported protocol claims retired, one real hardware comparison retained** |

## Verification log

- **ArcToGPU.** The original example always skipped the store unless
  requested. The unmocked compiler now verifies the store, accumulator
  and PC at the halt instruction (address 4). A host with GPU support
  also runs the comparison automatically. Here the missing ArcToGPU
  lowering flag was reported and the real harness rejected startup.
  All 12 CPU, capability and runner checks passed. On a GPU host use
  `RHDL_ENABLE_ARCILATOR_GPU=1 bundle exec rspec spec/examples/8bit/hdl/cpu/arcilator_gpu_parity_spec.rb`.
  That command failed here as required. The cold compiler initially
  exceeded ten seconds under load. Compiling once for both examples
  yielded one passing compiled program and only the expected hardware
  failure when forced. Actual GPU parity remains unverified on this host.
- **Timer.** DIV reset correctly produced one increment from a high tap.
  Selecting a low tap with TAC instead returned 0 where 1 was expected.
  Sampling the enabled, selected clock line now covers frequency changes
  and disable edges as well as DIV resets. Both new tests passed through
  the handwritten Ruby model and the native interpreter of its MLIR.
  All 24 timer checks passed, including CPU-driven ROM programs.
- **Speed control.** The handwritten board uses a one-step-per-clock
  host input introduced by `91ff88c0`. Its divider, cartridge and DMA
  activity, pause, step and reset behavior now run on both paths at
  every phase. The SDRAM scheduler lives in the reference VHDL and has
  six states, unlike the host divider. New tests synthesize this actual
  controller with GHDL, raise its CIRCT design into Ruby and regenerate
  the MLIR. They check the 16-cycle entry and exit delays, pause, DMA,
  cartridge waits and 128-clock refresh. Neither controller has a
  savestate bus. The claim that reference speedcontrol.vhd has one was
  incorrect. Reset during pause now has executable coverage. All four
  scheduler tests also passed with Ubuntu 24.04 GHDL mcode 4.1.0.
- **MBC3.** Fourteen interface signals were absent. The first read test
  failed at `enable`. Tests now make actual card accesses, restore clock
  and bank snapshots, check host timestamp strobes, roll over day 511
  and count 32,768 oscillator enables per second. The 22 bus descriptions
  and prior empty clock examples are covered by 11 multi-step scenarios.
  All 82 speed and mapper examples passed, including four checks of the
  imported scheduler. These RTC tests exercise the mapper itself. The
  Game Boy board exposes a cartridge bus for an external cartridge.
- **PPU.** A handwritten row delivered about 43 of 160 pixels and the
  full-frame stripe program disagreed on 19,944 pixels. After the background
  fetch correction the native LCD sampler still discarded consecutive writes
  from the internal clock divider. New bus tests failed on all three backends,
  then passed (15 examples total) with the explicit LCD clock-enable output.
  Two complete frames of the shared stripe program passed from a cold reset
  and a longer run retained all 23,040 expected pixels through frame 17.
  Seven object render and OAM tests failed before sprite wiring, then passed
  in native simulation. A board program then transferred all 160 OAM bytes.
  The first object timing sweep missed the hidden X=0 fetch. An additional
  test holding CE low for seven system clocks exposed a lost upper object
  bitplane. The corrected hardware holds the requested plane until the
  enabled edge. Eighteen combinations of object position and fine scroll
  now check stalls including a second object in the same tile.
- **Line timing.** With SCX zero, window disabled and no objects, an
  Icarus trace of the upstream video module showed FF44 changing three
  dots before mode 2. The DMG and CGB Ruby simulations both held LY 102
  for those three extra dots. The native simulation also granted VRAM
  access on dot 79. Tests check all 154 physical lines, taking the
  start of mode 2 as dot zero.
  Mode 3 spans dots 80 through 251, VRAM denies access on 79 through
  252 and OAM closes one dot before a search. LY 153 is visible for six
  DMG or eight CGB dots. The coincidence flag for zero rises at dot 8
  of physical line 153. The physical line count and VBlank cadence remain
  unchanged after the startup line.
- **LCD startup.** Icarus showed 453 dots on the first line after
  enabling LCDC, with no OAM search. The hand model originally spent
  456 dots there and reported mode 2. Mode 3 now starts at dot 78 and
  HBlank at 250. VRAM and OAM lock on 77 and reopen at 251. The first
  ordinary mode 2 starts on 453. The same transitions were measured
  in DMG and CGB modes with the remaining visible lines at 456 dots.
- **Palette timing.** With the shorter startup line, immediate
  palette lookup emitted pixels on dots 90 through 249. The reference
  latched palette data and emitted dots 92 through 251. A write to
  FF47 on 156 and another on 170 now affect pixels 66 through 79.
  A one-dot pulse on 249 changes only pixel 159, already in HBlank.
  The fetcher advances independently of these two output stages.
- **STAT timing.** The first two OAM requests came on 453 and 909
  instead of 451 and 907. HBlank requests came on 250 and 705 instead
  of 251 and 706. All three checks initially failed, including the
  combined source. The corrected signals overlap for one dot. Tests
  also check every visible OAM pulse and the OAM to VBlank handoff
  without a second edge. The isolated pipeline passed all 29 examples
  and a second 154-line scan through the native interpreter.
- **Sequential hierarchy.** The pure Ruby trace skipped a sprite at dot 97
  because its child consumed the fetch before the parent sampled it. The next
  pixel was shade zero in Ruby and shade two in generated MLIR.
  Both Ruby hierarchy scenarios then failed an independent eight-signal
  waveform. Parent and child registers now sample a single edge, synchronous
  RAM reads see the previous byte and pending writes use sampled signals.
  The cached and uncached Ruby models and both native paths agreed across
  three clocks. All 323 behavior, memory and sequential examples passed.
  The flipped-object trace also agrees with Ruby on all 456 clocks.
- **CPU.** Before the decode fix both conditional CALL and RET issued
  a single opcode read. All four conditions now cover taken and untaken
  paths, return address bytes, idle bus cycles and stack pointers. The JP
  and RST cases are board tests in `sm83_spec.rb`. The RST tests install
  and execute real cartridge handlers at addresses 0x00 and 0x38.
  The initial opcode sweep exposed single-cycle STOP and illegal opcodes
  that kept executing. The direct CPU tests cover all base and CB opcodes.
  A floating 0xff bus during interrupt entry also executed RST 0x38 and
  corrupted the stack. The corrected entry issues only the expected return
  address writes and fetches the service vector. HALT and STOP now stall
  and wake on their respective sources. The KEY1 board test checks both
  the readback and the CPU to video clock ratio in both directions.
  The direct CPU suite passed 16 tests including decimal adjust for
  all 4,096 accumulator and flag combinations. The CPU, board, link
  and timer regression passed 248 examples. After the decimal adjust
  correction a separate 19-million-clock boot ran the real DMG reset
  program, unmapped the boot ROM and reached the cartridge in 11m25s.
- **Guest LY reads.** Free-running loops using `LDH A,(n)` and
  `LD A,(HL)` both reported a maximum of 152. Each missed the six-dot
  pulse at 153. Each guest now saves three samples around each of
  155 consecutive line boundaries and still computes the minimum and
  maximum. Independent Verilator runs of both the staged design and
  the handwritten candidate agreed on all 465 samples per case. When
  the second read finishes 454 dots after LCD enable the sequence
  at rollover is `152, 153, 0`. One extra NOP moves it to `152, 0, 0`,
  giving a maximum of 152. Sampling at T2 failed that second check
  by one dot. Sampling at T3 passed both delays with both opcodes.
  Substituting a load of the same duration from a different register
  pair also failed each addressing test. The pre-fix board failed
  all nine targeted CPU and PPU examples. An isolated cold native
  compilation of the combined design passed all four guest cases
  and two complete frames of the stripe program. The combined checkout
  passed all ten targeted timing and stripe tests. The independent
  Verilator replay of Prince of Persia passed all 17 named scenes.
  Of 1,002 snapshots, 999 matched the staged model pixel for pixel.
  The three transient frames differed by 479 pixels in total.
- **APU.** The 13 original behaviors first failed, then the 94 ordinary
  examples passed. Independent GHDL traces matched 1,604 observations
  for each setting of pop removal.
- **Reliability.** A source check found seven stale guards that could
  turn missing local hardware files or a NameError during flattening into
  skipped tests. Those groups now require their components directly and
  report the failure. The six component files passed 195 examples. The
  flattened board check also passed. Seven existing slow LCD examples
  timed out while replaying a frame separately for each assertion.
  The LCD spec now shares a full Ruby frame between those examples
  and checks the entire display window, sync pulse and blanked RGB
  outputs. The independent MLIR scan test remains enabled. The native
  loop first exceeded the ten-second deadline when resolving a clock
  name on every edge. It now caches the clock index and has a 60-second
  budget. All 34 LCD examples passed including a complete native scan
  in 8.6 seconds under load.
- **Divider integration.** At normal hardware speed both IRQ pins went
  low before the CPU could sample them. A program read IF bit 1 as zero
  after enabling LY coincidence. A second program never woke from HALT
  when its serial transfer completed. An externally clocked byte sent
  between CPU enables also read 0 instead of 0x5a. The IRQ state and
  serial input history now advance on their receiving clock enables.
  The revised program clears IE after reading IF to avoid a second
  HALT with a pending request. All eight divider and STOP checks passed.
- **Compiled board reuse.** The loaded, single-process run reported 33
  timeouts in the first 668 cases. Most were repeated setup of the same
  CIRCT board for short instruction tests. The new runner tests first
  failed with `unknown keyword: :ir_json`. The runner now accepts the
  handwritten payload explicitly and rejects combinations with `hdl_dir`
  or `top`, as well as unrelated hardware. The RSpec groups compile once,
  freeze the JSON and allocate a simulator per guest. Without any tools on
  `PATH` one guest halted and stored 0x5a while the second retained its
  initial RAM and zero cycle count. Gameplay continues to compile the
  selected source. There is no process-wide cache.
- **Serial guest timing.** The previous SC-start check accepted any
  integer and the completion program idled far past HALT. The replacement
  clears A before reading SB and SC and verifies the exact accumulator
  and halt address. A running transfer reads 0xff. The final read of
  0x7f occurs at clock 7,228, with the PC at 0x0112. Four clocks later
  the processor is halted at 0x0113. A separate Verilator run confirmed
  these clock boundaries. All eight payload and serial checks passed.
- **Runner setup.** The separate headless and CLI interface examples
  both exceeded ten seconds inside full-board JSON generation. The latter
  built the same board twice and could turn a NoMethodError into a skip.
  The two full-build checks now have a bounded 60-second budget. The
  behavior groups use the same immutable board fixture with an explicit
  backend and close each runner. All 63 CLI, runner, serial-start and CB
  interrupt examples passed with no pending cases. The interface build
  took 12.7 seconds. All three backend selection checks passed again
  with assertions on the actual native backend.
- **PPU setup.** Under contention the 920-case sweep had four timeouts
  in the video pipeline, at the CGB tile, DMG STAT write, flipped object
  and OAM access examples. All 891 examples outside that group passed.
  The pipeline fixture now projects the freshly generated MLIR once and
  loads the frozen CIRCT payload into a new simulator for each scenario.
  A full differential row and the 154-line compiled test also load MLIR
  directly. The row driver samples every dot after VRAM settles on clock
  low, before the same rising edge. The video and sprite units use clock
  only for positive-edge state updates, so a duplicate high-level settle
  before the low phase is unnecessary. All 29 pipeline tests then passed
  in 9m53s with the original limits. The four cases above finished in
  76.3, 3.8, 126.3 and 66.5 seconds respectively. The shared driver
  also passed all 20 CPU bus cases, six link, timer, speed and mapper
  checks and both slow GHDL sound comparisons.
- **Native reset.** All three native engines retained 42, 51 and 67
  in high RAM, work RAM and video RAM after `sim.reset`. All kept
  bank 2 at 0x4000, a frame count of one and a stale first pixel.
  The bus fixture now checks both the selected bank and fixed ROM,
  the live boot ROM data pin, debugger memory, the frame counter,
  the cleared framebuffer and the location of the first new pixel.
  After rebuilding all native engines, the interpreter, JIT and compiler
  each cleared the RAM mirrors, returned bank 1 at 0x4000, retained
  both ROM images and placed the next pixel at the origin. All 18 bus
  examples passed, including the three previously failing reset cases.
- **Related regressions.** The mapper, speed, CPU, scheduler, bus and
  8-bit capability run passed all 288 examples. The real GPU branch
  remains available for equipped hosts. After the final interrupt and
  PPU startup timing changes, the 50-test GB top-level run passed again,
  including the full 19-million-clock DMG boot and cartridge handoff.
  The final handwritten inventory contained 922 cases. Matching
  descriptions and file names confirmed all 922 passed across runs.
  The single-process run contributed 916, the pipeline rerun added the
  four former timeouts, and separate runs covered the long boot and a
  CB interrupt test added after the single-process run started.
- **Apple II CLI.** `rhdl examples apple2 --demo` exited with
  `invalid argument: -m hdl` at the runner. The parser failed all six
  new examples. The corrected CLI selects Ruby by default, maps the
  legacy HDL alias to IR when a native backend is requested, and exposes
  explicit Ruby, IR and Arcilator modes. All 52 task examples passed.
  The real demo loaded its program, entered Ruby mode and exited cleanly
  on interrupt.
- **Documentation smoke test.** The old quick start failed to define
  `Counter` because it lacked the sequential DSL. Its hierarchical
  example also failed to resolve `ALU` and `Register`. CLI examples
  used a removed `apple2` command and CPU components absent from
  `rhdl tui --list`. Later checks caught the gate-level ALU example
  passing one integer per bit instead of one per lane, and a call to
  nonexistent `set_breakpoint` in the 6502 guide. The corrected ALU
  agrees with Ruby at 15 and the 6502 stops at 0x8004 with byte 66
  stored at address zero. All seven MOS 6502 snippets passed on retry.
  Across the guides, 98 Ruby fragments parsed and 78 examples ran,
  including all eight input combinations for the exported and re-raised
  full adder. The component reference adds 13 examples with 16 value
  checks, all passed with an empty tool path. The README reference
  simulator and native payload reload also work without CIRCT on `PATH`.
  The link check covered 157 local targets. CLI checks matched all 66
  TUI component names, compared flags on 141 sample commands with
  command help, and confirmed 24 documented Rake task names.

## Reproduction

Use the pinned CIRCT tools, GHDL, native IR backends and the Game Boy
reference submodule. CI checks out submodules recursively. For a local
checkout the reference can be initialized separately.

```sh
git submodule update --init examples/gameboy/reference
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/gameboy/hdl
bundle exec rspec spec/examples/gameboy/import/unit/speedcontrol_spec.rb \
  spec/examples/gameboy/utilities/ir_runner_spec.rb \
  spec/examples/gameboy/utilities/cli_spec.rb
bundle exec rspec spec/rhdl/cli/tasks/apple2_task_spec.rb
bundle exec rspec spec/examples/8bit/hdl/cpu/arcilator_gpu_parity_spec.rb \
  spec/rhdl/sim/native/ir/gameboy_bus_spec.rb \
  spec/rhdl/hdl/sequential_hierarchy_spec.rb
```
