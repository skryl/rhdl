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
- [x] 6. Avoid filtering the full dashboard on signal updates.
  **Red** Measure 18 live browser frames with the same simulation and the
  panel backdrop blur alternately enabled and disabled. Check the computed
  panel style in Chromium. **Green** Remove the repeated filter while keeping
  the themed backgrounds. Exit when the other panels avoid the same full
  dashboard effect as Game Boy I/O and navigation and interaction still pass.
- [x] 7. Recheck asynchronous editor resizes after the faster panel change.
  **Red** Reproduce a hidden Vim canvas reset and the resulting 49 draw
  calls after changing viewport size on Signals. **Green** Keep the last
  nonzero editor geometry while hidden. Exit when the same test sees no
  hidden Vim draws and the canvas is sized correctly on reopening.
- [x] 8. Reuse the connection list when asynchronous layout finishes.
  **Red** A slow Chromium run repeated one unchanged list render after
  layout. **Green** Reuse the rendered list for the same node and schematic
  entry. Exit when the live browser test and a deterministic test covering
  both reuse and invalidation pass.
- [x] 9. Batch visible wire segments.
  **Red** The WebGL probe recorded a separate draw for each straight
  segment of every wire. **Green** Issue one instanced strip draw for all
  segments. Verify each bend, endpoint, color, zoom-dependent width and
  the vertex divisors on consecutive draws. Exit when the WebGL and
  browser tests pass with both traced and untraced panels.
- [x] 10. Check dense visible waveform rendering.
  **Red** Count canvas operations in a traced view of a running board.
  **Green** Preserve every transition, including changes at the window
  boundaries, while limiting repeated stroke calls. Exit when the
  active and hidden panel tests and the browser suite pass.
- [x] 11. Paint the last state of each Game Boy packet.
  **Red** Separate requests to the worker from static legend operations.
  Exercise zoom and inspect all four clock boundaries in one packet.
  **Green** Keep all requested signal samples, draw each visible panel
  once and redraw the legend only on first use, theme or size changes.
  Exit when the clock, visibility, WebGL and control tests pass.
- [x] 12. Keep the schematic usable after a drawing worker fails.
  **Red** Block worker construction, then simulate a worker failure after
  transferring the canvas. Check whether zoom and wire drawing still work.
  **Green** Retain a usable page canvas or rebuild it once on failure.
  Ignore stale errors and avoid starting hidden views. Exit when the worker
  client tests and the Chromium WebGL, zoom and visibility checks pass.
- [x] 13. Keep graph layout off the display thread.
  **Red** Measure the first real schematic layout on Apple II and Game
  Boy. Check how much time the page spends in a single task. Require an
  actual background layout and routed wires. **Green** Load the ELK
  engine only for diagrams, cancel superseded work and keep a fallback
  for blocked workers. Check the desktop copy, interaction, visibility,
  real layout output and the cost of opening both diagrams.
- [x] 14. Avoid copying the entire layout for activity and viewport changes.
  **Red** Count full geometry copies during traced updates and repeated
  zooms. **Green** Retain each new layout in the drawing worker and send
  changed visual state separately. Verify every activity flag, selection
  clearing, the replacement layout and the normal and fallback paths.
- [x] 15. Fetch only the screen that will be drawn.
  **Red** Count worker transfers while inspecting components, signals,
  Apple II text and graphics. Hold a screen read through a tab change,
  reset or replacement of the machine. **Green** Request the visible
  page at display refreshes and bound outstanding reads. Check the first
  and last characters of the 1 KiB page on return while paused. Confirm
  that unchanged text stays in place and serial terminals and debugging
  still work.
- [x] 16. Check Game Boy navigation separately from document visibility.
  **Red** Inject a hidden framebuffer read and a hidden debugger table
  update separately. **Green** Switch from I/O to Components and Signals
  during live play. Require continued hardware frames in both views and
  compare the image, frame counter and program counter on return.

## Results

At `337cbc9b`, all 512 web unit tests and all 30 Chromium tests passed.
The browser tests included both xv6 boots and verified hidden and
active panels, software WebGL recovery and dense signal rendering.

The new browser probe caught 1,035 hidden waveform canvas operations in
15 animation frames with tracing off. With tracing on the hidden watch table
also rendered 15 times. After switching through all tabs, both runs recorded
zero hidden canvas operations and table renders. The schematic, component
inspector and memory views already stopped drawing while hidden.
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
one late Vim paint after navigation and no recurring hidden editor
draws across 540 further animation frames. Removing the shell backdrop
filter exposed a delayed resize behind that single paint. With the
old handler, resizing the page could set the hidden canvas to 0 × 0.
The editor now observes the canvas dimensions and resizes its buffer
only when visible. Chromium checks that the buffer survives a resize
on Signals, then matches the displayed dimensions on reopening.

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
the Game Boy input and display tests. With the worker and pin tracer,
all 487 unit tests and all seven required Chromium cases passed locally.
A separate second run of the visibility test also passed. A unit test
covers the late layout callback that used to re-render the connection list
on a busy host. The list refreshes on a new node, updated schematic or
restoring a previously cleared selection.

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

### Visible panel cost

The I/O view of the Game Boy already suppressed the shell's backdrop
blur. Chromium still filtered the controls and main panel on other tabs.
A separate profile on Verilator with tracing disabled, a 1620 × 1260
viewport and software rendering measured the mean time between animation
callbacks. Each tab ran with blur on, off, off, then on. Each run measured
18 intervals after five warm-up callbacks. Only the CSS backdrop filter
changed within each comparison.

| Active tab | With blur (ms) | Without blur (ms) |
| --- | ---: | ---: |
| Components | 97.9 | 20.9 |
| VCD + Signals | 96.4 | 17.3 |
| Schematic | 101.0 | 17.4 |
| Memory | 122.0 | 19.4 |
| Editor | 168.8 | 19.2 |

These are UI callback intervals on a shared host. Simulated clock speed
and the number of completed game frames varied independently. The
regression check verifies the computed dashboard styles and live signals
in Chromium to avoid imposing a host-dependent speed threshold in CI.

### Traced signals and wire activity

The WebGL pass now sends nine floats per segment instead of repeating
the same data for four vertices. A shared buffer supplies the four
corners. In a separate Chromium comparison, five 660 × 450 readbacks
were pixel-identical to the previous renderer. These used straight and
routed wires, a missing endpoint, changing activity and four zoom levels
from 0.25 to 2.25. The browser regression checks wire attributes after
the rectangle pass when zooming. It also verifies that zoom alone does
not redraw the legend and that a theme or size change repaints it.

On the Game Boy Level 1 scene in Chromium, a probe counted 3,060 operations
in 45 traced schematic callbacks. Separating the counters showed four
render requests and 64 legend operations per frame. A second probe compared
nine hardware frames before and after panel batching. The worker received
36 requests before and nine after. The legend cleared 36 times before and
zero after. With tracing off, all nine live signal updates still appeared
without painting wires. In the debugger test, four samples still reach the
trace and watch views. The final one supplies the panel state.

The traced waveform probe included text, fills and strokes. Before batching
it counted 214,843 operations over 45 updates, about 4,774 per update.
After batching it counted 559 over 13 updates, exactly 43 per update for
the same signals. A 1,201-sample unit test checks every visible edge and
the level entering the plot. The Apple II browser test recorded 7,822
strokes for 11 signals over 15 refreshes before the fix. It now requires
at most 345, including the axis and grid lines. These counts measure
rendering work. They do not measure the simulator's clock rate.

### Drawing worker failures

Blocking worker construction left the page with a transferred canvas.
Letting the worker start but failing context creation also left the
diagram blank. In Chromium, neither zoom button produced a wire draw.
The client now tries worker construction before giving up the canvas.
After a transfer failure, the active graph can rebuild on the page
using a fresh canvas. Three unit tests cover both cases, failed posts
and stale replies. Chromium passed the WebGL test with the injected
failure, the normal zoom and pan test and the panel visibility test.

### Diagram layout

ELK's bundled dispatcher queued a task on the page for each layout.
Opening the Apple II and Game Boy diagrams took 1,802 and 1,915 ms in
one page task in Chromium. The layout now runs in the ELK worker.
The production application bundle fell from 2,995 to 1,531 KiB. The
layout module is loaded separately on demand.

In a second comparison with both browser runs pinned to one CPU, the
longest page tasks were 2,066 and 1,980 ms before the change and 131
and 354 ms afterward. These are measurements of page responsiveness.
Total time until layout finished varied with contention and included
worker startup. All coordinates and sizes of symbols, pins and nets and
all bend points matched byte for byte, covering 252 Apple II wires and
256 Game Boy wires. The desktop prebuild copied all four worker modules,
the main bundle and every WASM file unchanged.

### Live updates after layout

The Chromium visibility test caught eleven complete diagrams being
sent in eleven traced updates. It now requires live activity with no
geometry copies after layout. The worker replaces its geometry when
the diagram changes or routing completes. Unit tests cover selection,
toggling and active state for nets, pins and wires, including clearing
all three flags and updating the lookup map.

In a 40-step zoom probe, the number of complete diagram copies fell
from 40 to zero on each board. For Apple II the 40 calls to
`postMessage` took 38.41 ms before and 0.16 ms after. Game Boy took
42.24 and 0.42 ms. The activity arrays were 638 and 669 bytes,
respectively, in addition to the viewport and palette. Timings cover
only the call on the page. A separate Chromium replay compared the
workers on two themes, four zoom levels and a changed route. All pixels
of ten successive 660 × 450 frames matched for each of WebGL and
Canvas 2D.

### Screen reads while inspecting a running board

The page stopped drawing hidden displays, but Apple II still sent a
3,072-byte text buffer and an 8,192-byte graphics buffer with every
clock reply. In Chromium with tracing off and 20 cycles per batch, a
probe counted 6,510,592 bytes of screen data in 30 display refreshes
on Components and 5,530,624 bytes on Signals. At 20,000 cycles per
batch the same probe counted 450,560 and 428,032 bytes respectively.
Both views now transfer zero screen bytes at either setting. The clock
continues publishing signal values and UART changes independently.

The visible display now requests one page at a time. In the first
30-refresh text sample at 20 cycles per batch, screen traffic fell from
3,886,080 to 30,720 bytes. In graphics mode it fell from 4,021,248 to
229,376 bytes. These counts measure transferred buffers. The simulation
and host load varied across the runs.

The Apple II interleaves three groups of eight lines in a single KiB.
A test with the configured 128-byte stride originally requested three
KiB. An unchanged text screen also replaced its contents every refresh.
Both regressions now pass. Chromium wrote the first and last displayed
characters via Memory, opened I/O and read them back while the cycle
counter remained paused. Unit tests also held a read through a mode
change, tab change, reset and machine replacement. TypeScript, 160
focused unit tests and ten Chromium cases passed.

The initial combined suite passed all 519 web unit tests and 30 browser
integration cases with Chromium required. It covered hidden renderers,
live and paused views, worker startup and fallback, diagram layout,
WebGL wire drawing, editor and terminal interaction, and tab changes
while a simulation was running.

The Game Boy navigation regression caught four injected hidden LCD reads
in one trial and three debugger updates in another. Three consecutive
runs of the production build passed. The worker advanced at least three
hardware frames per tab. On both hidden views it made zero framebuffer
reads, canvas submissions and debugger table updates. All 23,040 pixels,
the frame counter and the PC matched the board on return to I/O.

### Main-thread cost by tab

At `1930d45f`, the production bundle passed 522 web unit tests and
31 Chromium integration cases, including panel visibility and live
Game Boy navigation. From `web/`, run the following after `bun run build:prod`.

```sh
bun run bench:gameboy:tabs 180 24 01101001
```

In headless Chromium 145.0.7632.6 at 1440 × 960, each tab ran eight
trials of Level 1 on scheduled Verilator. The order balances four trials
without tracing and four with it. All 48 trials ran the same 12,640,320
dots after 24 warmup periods. Each advanced the frame counter from 825
to 1,005, with 720 debugger samples, 47 pins and 10 watches. Each traced
trial recorded 11,134 changes. Every untraced trial recorded zero.
The browser used logical CPUs 1 through 4 on an EPYC 9V74 with no
competing test jobs or CPU quota throttling.

| Visible tab | CPU ms/frame off | CPU ms/frame on | Difference in ms | Hardware FPS off | Hardware FPS on |
| --- | ---: | ---: | ---: | ---: | ---: |
| I/O | 3.42 | 3.79 | +0.37 | 58.67 | 59.60 |
| Components | 4.89 | 5.13 | +0.24 | 58.63 | 59.82 |
| Signals | 3.95 | 5.07 | +1.12 | 58.62 | 58.48 |
| Schematic | 5.32 | 7.59 | +2.27 | 59.77 | 59.45 |
| Memory | 4.76 | 4.79 | +0.03 | 57.55 | 58.79 |
| Editor | 3.43 | 3.94 | +0.52 | 59.55 | 59.13 |

CPU time uses Chromium's `TaskDuration` with `threadTicks` on the page
thread. It includes handling clock replies, sampling, updating controls
and rendering. It excludes worker, compositor and GPU time. The simulation
worker spent 9.88 to 12.03 ms per frame in clock calls across these
groups, overlapping the page work. Rates use total hardware periods
divided by elapsed time. Differences use unrounded group averages.

Schematic and Signals showed the largest increase with tracing. The
short trials varied enough that enabling tracing sometimes coincided
with a higher frame rate. For example, the four I/O runs with tracing
off ranged from 56.26 to 60.21 FPS. Use the
[longer pacing test](2026_12_27_gameboy_native_clock_prd.md) for timing.
Across 8,640 measured periods, all 1,440 I/O frames were read and
submitted to the canvas once each. The other 7,200 periods ran without
any Game Boy LCD reads or LCD canvas submissions.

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
- Combining draws can hide missing edges or wires. Check the path points,
  routed segment data and WebGL state as well as the number of draws.
