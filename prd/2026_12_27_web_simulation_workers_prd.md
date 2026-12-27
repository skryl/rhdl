# Run every browser simulator off the display thread

## Status

Completed 2026-12-27

## Context

Game Boy runs the board in a dedicated worker and presents accepted
hardware checkpoints on the page. The other web runners still clock
WASM from the page. Large batches delay input, redraw and pause. Unlike
Game Boy, these backends have no portable full-machine checkpoint ABI.
Their worker must own the machine for the life of the session.

This implements simulation ownership from the
[broader live UX proposal](2026_02_26_full_live_ux_worker_prd.md).
Related work covers the [Game Boy clock](2026_12_27_gameboy_native_clock_prd.md),
[renderer activity](2026_12_27_web_renderer_visibility_prd.md) and
[pin capture](2026_12_27_web_pin_trace_prd.md).

## Goals and non-goals

- Use a worker for Generic, CPU, MOS6502, Apple II, RISC-V xv6 and Linux
  with every supported backend. Keep Game Boy's checkpoint transport.
  Cover stepping, tracing, breakpoints and input as well as normal Run.
- Preserve the debugger, keyboard, terminal, memory, program loading and
  reset controls. Keep the page in charge of DOM, input and rendering.
- Use the same compiled module on the worker with ordered operations,
  one in-flight run batch and bounded data for screen and memory views.
  Reject stale sessions and make startup failure and fallback visible.
- Leave hardware generation and supported runner/backend combinations
  unchanged. Avoid copying raw WASM heaps, replaying from startup or
  requiring shared memory. A full redesign of schematic layout and the
  global UI store is outside this change.

## Phased plan and implementation checklist

- [x] 1. Establish the resident worker and protocol.
  **Red** Show that real Apple II startup and stepping execute in the
  page. Exercise the new protocol against actual WASM and simulate stale,
  failed and out-of-order replies. **Green** Load the registered module
  in the worker, initialize the design and assets, expose typed commands
  and signal metadata, and release all resources on cancellation. Exit
  when the protocol and machine tests pass and both browser and desktop
  bundles include the worker entry.
- [x] 2. Connect the application lifecycle and running clock.
  **Red** Check the active thread during initialization, run, pause, step,
  reset and rapid switching. **Green** Use the worker client for all
  remaining presets and manual designs, stop after the last requested
  batch on pause and keep the debugger in sync. Exit when progress is
  visible, a delayed reply cannot stall display events or overwrite a
  newer session, and unsupported workers have an explicit fallback.
- [x] 3. Complete live I/O, memory and debugger paths.
  **Red** Exercise mapped displays, keyboard input, UART, trace export,
  exact breakpoints, memory windows, edits, reset vectors, snapshots and
  disassembly with asynchronous replies. **Green** Share the worker's
  accepted state with these consumers and order their writes. Exit when
  the affected unit and real-browser paths pass, including xv6 shell I/O.
- [x] 4. Complete Game Boy debugger coverage.
  **Red** Detect foreground clocks during steps and breakpoint runs.
  **Green** Advance the same hardware on the worker, preserve exact dot
  counts, tap timing, tracing and cancellation. Exit when debugger and
  continuous play tests pass on the supported board engines.
- [x] 5. Verify the matrix and publish instructions.
  **Red** Make fallback, missing bundles, dropped state and inactive
  controls fail browser checks. **Green** Run targeted and full web tests,
  type checking, production builds, checked-in simulator verification and
  the CI browser cases. Document ownership, troubleshooting and actual
  test coverage. Exit when the supported presets are exercised in Chromium
  and the CI job includes worker checks.
- [x] 6. Keep view controls in sync with first startup.
  **Red** Hold the initial Apple II worker response and check which
  navigation and runner controls are clickable before their handlers
  exist. Reproduce the terminal timeout in the full browser suite.
  **Green** Enable those controls when their bindings are installed.
  Verify delayed startup, tab changes, both terminal modes and runner
  selection, including the fallback path.
- [x] 7. Bound temporary memory for signal reads.
  **Red** Count allocations for an indexed snapshot and track Apple II
  Arcilator's free space across creation and repeated breakpoint lookups.
  **Green** Reuse one allocation within each snapshot, keep named reads
  available and free temporary buffers in stack order. Check memory growth
  and failures. Compare signals from the old and new paths on real WASM,
  then rerun the browser tests for all supported presets.

## Verification record

- An Apple II startup and 127-cycle step originally made one creation
  and one clock call on the page. The worker check now observes zero
  for both. It holds a reply through Pause, Reset and a switch to the
  8-bit CPU. Reset used to allow the remaining fragments of a 15,000-cycle
  step to run. The following 13-cycle step now stops at 13.
- Without a display callback the run loop originally stalled at cycle
  10. The worker advances to a breakpoint at 23 and paints the stopped
  machine once. The browser verifies a manual counter at cycle 3 and
  the corresponding final counter value in its downloaded VCD.
- Worker metadata and page-side WASM probes cover 16 preset and backend
  pairs. The 8-bit and MOS6502 presets support Interpreter and Compiler.
  Apple II, RISC-V xv6 and Linux also support Arcilator and Verilator.
  The manual preset uses the interpreter. Loading a precompiled Apple II
  binary with arbitrary IR could otherwise silently run Apple II.
- Application checks caught a missing display, a reset-vector timeout and
  ineffective memory writes during migration. All now pass, along with
  RISC-V disassembly, source maps and a complete xv6 boot with a shell
  command entered via Ghostty. Linux coverage includes loading and stepping.
- A hidden memory panel used to issue four memory reads through startup
  and one step. The test now observes zero until the user opens Memory.
  Memory and disassembly share one read with address wrap. Late asset,
  file and memory responses are discarded on a machine switch.
- The Game Boy Verilator path originally called the foreground clock
  five times across startup, reset, a 513-dot step and a breakpoint.
  All four engines now make zero such calls. A fresh Verilator model
  needs one evaluation with its clock low to load the saved fields.
  The browser test compares the entire debugger checkpoint with a
  direct run on each engine, including an 8,357-dot step on each
  compiled engine. The interpreter comparison covers seven dots.
- A reset interrupts a delayed multi-part Game Boy step. If a worker
  fails after 4,096 dots of a 5,601-dot step, only the 1,505 remaining
  dots run locally. Failed and superseded requests cannot overwrite the
  last published state.
- The memory inspector chose 0x00F0 for a read that needed 0x20F0
  after a pending batch. It now waits for the same boundary as the
  program counter and discards reads on reset or replacement. The runner
  and backend selectors stay locked together during startup. Two tests
  failed before this change and now cover success and failed startup.
- A desktop prebuild accepted a bundle missing RISC-V Verilator.
  It now verifies every simulator in the source stamp and requires the
  schematic and both simulation workers. The incomplete copy failed
  the new check and the restored copy passed. A unit test also checks
  for a stale binary and missing workers.
- The full Chromium run passed both xv6 boots and 27 other cases but
  timed out opening the terminal. Delaying the first Apple II worker
  reproduced the clickable terminal button before its listener existed.
  The runner selectors, Load, tabs and toolbar now enable when their
  handlers are ready. Eleven focused browser and binding tests passed,
  including the delayed startup, editor and interactive terminal.
- Arcilator's fixed Apple II staging heap lost 65,536 bytes over 4,096
  lookups of the same CPU signal. Padding nested blocks to the allocator's
  eight-byte alignment and releasing the startup buffers in reverse
  order recovered the entire allocation. A test with the shipped WASM
  checks the available space at startup and after repeated lookups.
- The Apple II compiler worker allocated and freed 363 result buffers
  per snapshot and the RISC-V compiler allocated 1,218. Both now use a
  single allocation. Unit tests cover named reads, WASM memory growth
  and cleanup on error. Chromium 145 compared every value at 30
  successive boundaries on all 16 preset and backend combinations.
  All 205,860 samples matched the original individual reads. In four
  alternating measurements the median time per snapshot dropped from
  82 to 10 microseconds for Apple II and from 308 to 25 microseconds
  for RISC-V. These are the costs of gathering signals in a worker,
  excluding clock execution and rendering.
- The shipped binary check now compares snapshot slots to reads by name.
  It passed on all 12 simulators. TypeScript, 519 unit tests and 15
  focused Chromium cases passed with the shared buffer implementation.
- The release run at `1930d45f` passed all 522 unit tests and 31 Chromium cases
  across 21 integration files with `RHDL_REQUIRE_CHROMIUM=1`. The
  desktop prebuild copied the web UI, simulation and Game Boy workers,
  terminal, schematic drawing and layout workers, and all 12 simulator
  binaries byte for byte. A separate build from a clean archive matched
  the UI and all five workers, including the terminal worker script.
  The optional mruby runtime was built separately for the complete local
  Chromium run. The [web guide](../docs/web_simulator.md) covers
  worker ownership, browser checks and recovery from startup failure.

## Acceptance criteria

Ordinary simulation, steps and breakpoint evaluation execute on the
worker with supported browser APIs. Rendering remains on the page or
its existing independent renderer. User commands take effect in order.
A superseded session cannot publish or restart the run loop. Backend
outputs agree with direct execution, and real browser tests observe
worker execution while the page stays responsive.

## Risks and mitigations

- User actions can race in-flight work. Sequence commands within a session,
  cancel superseded loads and check identity at every asynchronous boundary.
- Multi-megabyte ROMs, kernels and memory windows can swamp the page.
  Load assets in the worker and transfer bounded data per refresh.
- Browser policy can block worker startup. Report fallback visibly. After
  a resident machine has advanced, stop on failure and offer reload instead
  of silently returning stale results.
- Worker scheduling affects interactive timing. Use explicit completion
  signals and state comparisons in tests, with separate throughput checks.
