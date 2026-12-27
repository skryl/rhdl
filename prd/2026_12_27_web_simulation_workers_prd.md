# Run every browser simulator off the display thread

## Status

In Progress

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
- [ ] 3. Complete live I/O, memory and debugger paths.
  **Red** Exercise mapped displays, keyboard input, UART, trace export,
  exact breakpoints, memory windows, edits, reset vectors, snapshots and
  disassembly with asynchronous replies. **Green** Share the worker's
  accepted state with these consumers and order their writes. Exit when
  the affected unit and real-browser paths pass, including xv6 shell I/O.
- [ ] 4. Complete Game Boy debugger coverage.
  **Red** Detect foreground clocks during steps and breakpoint runs.
  **Green** Advance the same hardware on the worker, preserve exact dot
  counts, tap timing, tracing and cancellation. Exit when debugger and
  continuous play tests pass on the supported board engines.
- [ ] 5. Verify the matrix and publish instructions.
  **Red** Make fallback, missing bundles, dropped state and inactive
  controls fail browser checks. **Green** Run targeted and full web tests,
  type checking, production builds, checked-in simulator verification and
  the CI browser cases. Document ownership, troubleshooting and actual
  test coverage. Exit when the supported presets are exercised in Chromium
  and the CI job includes worker checks.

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
