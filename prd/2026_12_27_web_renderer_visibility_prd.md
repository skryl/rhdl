# Pause hidden web simulator renderers

## Status

In Progress

## Context

A browser profile of the live Game Boy runner found waveform and terminal
canvas draws while only the I/O panel was visible. Trace capture was disabled.
This work complements the separate simulator worker plan in
[the live UX proposal](2026_02_26_full_live_ux_worker_prd.md).

## Goals and non-goals

- Stop recurring paint work in inactive panels, including panels opened and then hidden.
- Preserve the data and input sessions behind each view. Return to a current,
  correctly sized display when the view becomes visible.
- Keep tracing, simulation rates, and backend selection independent of presentation.
- Leave simulator scheduling and schematic layout algorithms to their own work.

## Phased plan and implementation checklist

- [x] 1. Instrument browser draws, schematic worker requests, and panel mutations.
  **Red** Run a live simulation on I/O with the other panels hidden before and
  after visiting them. **Green** Demonstrate active rendering in visible views,
  classify recurring hidden draws, and record the baseline.
  Exit when the test can distinguish visible from hidden work.
- [x] 2. Suspend hidden renderers.
  **Red** Reproduce recurring hidden draws using the first phase's probe.
  **Green** Pause the affected renderers at visibility transitions, retain their
  data, and run repeated show/hide cycles. Exit when hidden recurring draws
  are zero, the visible views update again, and closing a view releases resources.
- [ ] 3. Verify integration and performance.
  **Red** Compare a live trace against the unmodified production bundle.
  **Green** Run browser interactions, unit tests, type checking and a production
  build. Exit when visible terminal input, waveforms, schematic navigation and
  simulation continue working and a second profile confirms the reduction.
- [x] 4. Separate static component views from live signal values.
  **Red** With tracing off, nine schematic renders and nine connection table
  renders were recorded over 15 display callbacks in the visible Game Boy
  schematic. **Green** Keep the live values current without repeatedly building
  the source text, connection list or untraced wiring. Exit when navigation,
  zooming, trace changes, and live values remain functional in Chromium.

## Results

The new browser probe caught 1,035 hidden waveform canvas operations in
15 animation frames with tracing off. With tracing on the hidden watch table
also rendered 15 times. After switching through all tabs, both runs recorded
zero hidden canvas operations and table renders. The schematic, component
inspector, memory, and Vim views already stopped drawing while hidden.
The Ghostty views and p5 loops needed explicit visibility handling.

With the schematic tab open on Game Boy and capture off, a second profile
recorded 40 signal updates without a single repaint of the wires or rebuild of
the connection list. With capture enabled on Apple II, the component inspector
formerly rewrote the same details in all 15 frames. The browser test now
requires live signals and traced wire updates without those static writes. It
also exercises a real terminal command, reopening a closed surface and resuming
the editor and waveform. A separate binding test covers the case where
the user changes trace mode while paused and there is no next simulation
poll to clear stale wire activity.

Run these checks in `web/` after generating fixtures and installing Chromium.

```sh
bun run build:prod
bun run typecheck
bun run test
RHDL_REQUIRE_CHROMIUM=1 bun test test/integration/renderer_visibility.test.ts
```

The focused Chromium regression pass also covered WebGL wires, zoom/pan,
trace controls, editor execution, mirb, xv6 UART input, memory highlighting,
and app navigation. The CI Chromium job requires the visibility test alongside
the Game Boy input and display tests. With the worker integration, all 478
unit tests and all six required Chromium cases passed locally.

## Acceptance criteria

Hidden waveform, terminal, editor, memory, source and schematic panels perform
no recurring painting or layout while I/O runs. Visible renderers resume with
current contents. Tests cover toggling without requiring an external ROM.

## Risks and mitigations

- Asynchronous initialization can finish after navigation. Recheck visibility
  before mounting and cancel observers at teardown.
- A hidden host has no usable dimensions. Fit the viewport after it is shown.
- A test that only checks for no work could pass if the view were broken.
  Confirm writes from active surfaces and exercise a second activation.
