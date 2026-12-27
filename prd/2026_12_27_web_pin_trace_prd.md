# Capture exposed signals in browser circuit backends

## Status

In Progress

## Context

The renderer investigation found that Start Trace left the Game Boy browser
on Verilator with tracing disabled. Direct ABI checks showed that Arcilator
and Verilator for Game Boy and Apple II always return disabled. Both RISC-V
adapters set a flag but return empty VCD. The Rust backends already provide
their own traces. The [worker design](2026_02_26_full_live_ux_worker_prd.md)
also calls for tracing while simulation runs outside the display thread.

## Goals and non-goals

- Let the user inspect **published** input and output values, in the live
  view and a downloadable VCD. Clearly identify sampling at batch boundaries.
- Keep collection disabled by default. Preserve native Rust VCD and the
  untraced worker clock.
- Leave hardware internals, physical-time inference, simulator binaries
  and the choice of default backend unchanged. A pulse between samples
  need not appear in a pin trace.

## Phases and implementation checklist

- [x] 1. Generate VCD for exposed pins.
  **Red** Show that a real precompiled board returns no VCD and reproduce
  the waveform parser truncating 32-bit values. **Green** Sample the actual
  exposed names and widths, emit changed values and incremental timestamps
  and preserve the high bits. Exit when disabled, stop, resume, clear,
  streaming and download tests pass without changing native VCD generation.
- [ ] 2. Integrate published worker samples.
  **Red** Reproduce a missing or empty trace on the default Game Boy worker.
  **Green** Check capture, pause, export, clear and resume through Chromium
  while continuing to advance the hardware in its worker. Exit when the
  UI reports the sample granularity and a real input transition appears
  in the downloaded VCD at a published boundary.
- [ ] 3. Verify each adapter and document behavior.
  **Red** Exercise all six previously empty traces with real board
  binaries. **Green** Compare captured values with live pin reads and
  run the production and integration checks. Exit when the board checks,
  type checking and browser regressions pass.

## Acceptance criteria

All six compiled board adapters can export a parseable nonempty trace.
The trace stays off unless selected, reports its sampling granularity
and remains distinct from the native Rust trace format. A run with
tracing off performs no additional signal reads for capture.

## Risks and mitigations

- Future adapters can have a real native tracer. Opt in by backend definition.
- The current WASM signal ABI returns 32-bit values. Reject unknown or
  unsupported widths and verify declarations against the design.
- Queued frames can be abandoned. Sample after the user-visible state
  is accepted. Avoid reads from speculative frames.
