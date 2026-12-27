# Pause hidden web simulator renderers

## Status

Completed 2026-12-27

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
- [x] 3. Verify integration and performance.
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
- [x] 5. Skip idle visible waveform redraws.
  **Red** Pause on the Signals tab and observe the canvas across 15 browser
  frames. **Green** Draw on new watch samples, VCD input, theme or size
  changes and first visibility. Exit when a paused waveform stays idle but
  displays the next sample or trace reset, even if the tab has been hidden.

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

Pausing on the visible Signals tab originally produced 6,975 canvas calls
in 15 animation frames. The same interval now produces zero. Each of a
theme change, viewport resize, clear and manual step repainted the paused
waveform. The Chromium check waits for Vim to finish its first asynchronous
paint before measuring the hidden editor. A separate Game Boy run found
one late Vim startup paint after navigation and no recurring hidden editor
draws across 540 further animation frames.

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
the Game Boy input and display tests. With the worker integration, all 479
unit tests and all six required Chromium cases passed locally.

## Renderer cost

To isolate presentation work, both sides used the same early Game Boy worker
prototype, Verilator WASM, Level 1 checkpoint and live input sequence. The I/O
tab was active with signal tracing off. Headless Chromium 145 ran on the same
two logical EPYC CPUs. Each run included 22 warm-up frames and 150 measured
LCD periods. Order alternated by pair. The frame benchmark ran without the
canvas probes or Chromium timeline recording.

| Pair | Original FPS | Hidden renderers suspended FPS |
| --- | ---: | ---: |
| 1 | 48.14 | 50.33 |
| 2 | 52.45 | 55.14 |
| 3 | 47.38 | 51.44 |
| Mean | 49.32 | 52.30 |

All 900 measured periods had distinct, consecutive presentations. The 6%
mean increase is specific to this host and workload. Worker execution time
also varied between runs. In a separate instrumented check of 84 frames plus
warm-up, the hidden text draw count fell from 24,073 to zero. The visible
Game Boy canvas continued updating. For performance of the later full-frame
worker, see [Game Boy timing](2026_12_27_gameboy_native_clock_prd.md).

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
