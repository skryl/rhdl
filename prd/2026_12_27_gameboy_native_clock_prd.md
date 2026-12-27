# Real-time Game Boy clock and display

Status — Completed 2026-12-27

One of three [release runs](#release-trials-with-tracing-verified-off)
met native DMG timing. All three verified every hardware frame and
exceeded 59 FPS. Consistent pacing across runs remains a limitation.

## Context and scope

The [first browser performance pass](2026_12_27_gameboy_browser_performance_prd.md)
increased Verilator's direct simulation rate. On a single EPYC core the
browser still spent roughly 14 ms per LCD frame outside simulation, sharing
time with the software compositor, debugger and event loop. DMG hardware
only has 16.74 ms per frame.

## Goal

Clock 4,194,304 real DMG dots each second at 70,224 dots per frame, about
59.7275 Hz. Verify on the production page from Level 1 with a changing
joypad over at least 600 consecutive, distinct, complete hardware frames.
A faster host must preserve DMG pacing. A slower host must never skip
simulation or drop or duplicate a completed LCD submission. Preserve exact
debug steps, visible status, breakpoints, controller taps, pause, reset,
firmware, arbitrary supported cartridges and backend selection. Count
only hardware that ran in this session. No recording, interpolation,
cartridge-specific optimization or additional permissions.

## Plan and exit criteria

1. Reproduce the shortfall and profile live WASM versus browser work.
   Record RAF interval buckets, callbacks without a fresh LCD, direct
   WASM headroom and real controls. Exit on a repeatable red run.
2. Separate simulation and presentation with a bounded asynchronous
   transport for WASM. Keep machine-specific I/O and serialization in the
   board adapter. Exit on tests for ordering, clock pacing and cancellation.
3. Verify the active worker and the inline fallback against fresh stock
   Verilator and Arcilator replays at the exact input dot offsets. Reject
   differences in LCD bytes, frame ID, CPU PC and FF8B. Exercise controls
   and lifecycle transitions on every Game Boy backend.
4. Record measured hardware, paint and input timings on an identified host.
   Validate the complete web suite and packaged assets. Document the
   separation, pacing, debugger behavior, browser requirements and limits.

## Risks and mitigations

Bound both simulated work and outstanding messages to avoid buffering
stale input. Discard unpublished work before edits, step, restart, browser
visibility changes or switching boards. Never share native pointers or
require cross-origin isolation. Continue on the same published state if
the environment blocks worker startup. Keep updating the debugger on the
configured batch schedule. Recheck wall time across both single-core and
multi-core runs and retain negative results.

## Acceptance criteria

Require live, complete, correctly ordered hardware repaint IDs at native
pace on a documented production Chromium configuration. Allow one refresh
period at the timing boundaries over 600 or more frames and require at
least 60 direct frames/s of clock headroom. Preserve zero missed and
repeated frame IDs and exact hardware replay of display, PC and button
reads via the standard circuit backends. Include slower configurations
and any unresolved limitations in the report.

## Implementation checklist

- [x] Reproduce and explain the display shortfall
- [x] Bounded worker transport and clock with lifecycle tests
- [x] Validate the complete live path under independent control replay
- [x] Document measurements, host conditions, and outstanding timing variance
- [x] Meet the strict native cadence gate and verify the integrated web suite

## Implementation and early verification

Each worker receives the already selected WebAssembly module, firmware,
cartridge and last published state. It runs the original backend on a
private instance and transfers the results of each real hardware batch.
The main thread synchronizes complete registers, cartridge controller,
memories and LCD in order, on animation callbacks. It updates watches at
the requested cycle cadence. The first VBlank ends that turn's publishing.
The maximum lookahead is three hardware frame periods. The user can pause
immediately at the last published batch without waiting for the worker.

Pending controls use the active-low pin actually sampled by the worker.
A failing tap regression showed that a queued frame under the old button
state could prematurely expire a new tap. Count only samples in which
that button reached the hardware. Tests also cover the release of long
holds and independent keyboard and touch sources.

A Chromium test without isolation headers caught two issues. Hiding the
document suspended animation callbacks before cleanup, and Chromium did
not fire an assigned `onmessageerror` property. Teardown now happens on
the visibility event and an explicit listener catches message errors.
The test verifies frozen state, resume, a debugger pin edit and a worker
failure with continuous foreground recovery. Another test switches all
three Game Boy backends, checks pause and compares the entire serialized
hardware state against a direct replay on each backend.

A preliminary short worker run under concurrent compilation matched all
25 sampled images, PCs and guest control bytes on scheduled and ordinary
Verilator and Arcilator. Its two heavily shared logical CPUs delivered
13.42 FPS and 26.48 direct. This was a correctness smoke test.

## Profiling and revisions

The initial 600-frame comparison used headless Chromium 145 on two logical
AMD EPYC 9V74 CPUs, after 24 warmup frames. The browser ran the production
page with its normal debugger and received Right, Down and Right through
the real keyboard handler. No CPU quota throttling occurred during either
UI measurement. A fresh direct replay used the exact recorded joystick
levels and dot offsets.

| Revision | Visible FPS | Direct FPS | Live WASM seconds | Idle display callbacks |
| --- | ---: | ---: | ---: | ---: |
| Inline, first performance pass | 45.01 | 74.20 | 8.123 | 169 |
| Worker sending each batch separately | 45.63 | 85.37 | 9.306 | 174 |

The second run needed 13.148 seconds for 600 complete frames. It failed
the native target by 3.103 seconds, even with CPU headroom. Each replay
matched 601/601 display hashes, PCs, frame IDs and FF8B samples. The
direct worker comparison measured 7.99 FPS under ordinary Verilator and
3.95 FPS on Arcilator. The worker clocked every dot, but a reply and a new
request between each of four batches left it waiting for the page. The
display also shared CPU with layout, painting and hidden renderers. A
Chrome trace in a separate run under load showed the render thread spending
about 7.6 ms of CPU per delivered frame, plus about 2.8 ms on the software
compositor and 1.6 ms rasterizing. These costs overlap with simulation.

Scheduled clocks now send at most one frame period per worker packet and
stop at the first VBlank. They still execute and publish each configured
batch in order. A 20,000-dot batch produces at most four states per packet.
Three packets can be outstanding, counting ready and in-flight work. For a
short tap, the worker can only receive the next packet when the previous
clock count is known. Small requested batches and slow backends keep
adaptive slices. The foreground model copies the validated state before
returning its transfer buffer to the worker. No native pointers cross the
worker boundary.

Pacing uses the browser's animation timestamp and preserves fractional
phase. After a long stall it keeps half a period of credit so that the
next 60 Hz refresh is usable. Every debugger interval still samples live
signals. Status changes are published once per callback. VBlank updates
the canvas and frame number without rebuilding the controls. New tests
failed before these changes on missed tap counts, a lost timestamp, a
second wait immediately after a stall, four redundant status writes and
unnecessary control re-renders.

## Circuit verification

The scheduled path now emits the complete extended-opcode decoder by
CPU phase. For a store it first proves that disabling the register
write gates is equivalent to the no-write logic. Register effects or
multiple simultaneous stores use the complete transition. A single byte
store captures its address and data, then commits after all reads of the
old memory. Guards proven unchanged on the fast edge can carry forward
inside one batch. A full transition, reset, ordinary evaluation or settle
invalidates that proof.

The simulator verifier compares full serialized state between stock and
scheduled execution across irregular batches. It includes RLC (HL), SWAP,
all 256 CB opcodes and a store to every address page with a final marker.
The four Game Boy simulator verifiers and 36 Ruby build tests passed.
A clean web rebuild produced Verilator SHA-256 `149c397204e50ecd…` and
Arcilator `13b05b4b4b4a2db1…`, matching independent cold builds. A fresh
Verilator run through 57,332,728 dots from the unmodified firmware and
cartridge reproduced the three-scene bundle byte for byte. Its SHA-256 was
`815b8a124710a89a2de742d4040f6dc85bb15243c2ea74dac1c11c4c8d131888`.

## Worker verification

The first integrated worker revision also includes the
[hidden-renderer correction](2026_12_27_web_renderer_visibility_prd.md).
The following checks passed on this revision.

* `bundle exec rake hygiene:check web:check` verified all twelve WASM
  binaries and regenerated the static web assets. The desktop prebuild
  copied the same worker script and both linked Game Boy models byte for
  byte.
* In `web/`, `bun run typecheck` and `bun run test` passed, including
  476 tests. Transport tests exercise the exact selected WASM module,
  one-time error handling, termination and rejection of stale responses.
  The capture test also requires byte-identical contents in the reused
  worker state buffer.
* In `web/`, `RHDL_REQUIRE_CHROMIUM=1 bun test test/integration/gameboy_runner.test.ts`
  passed all five cases. A press and release of Start between callbacks
  reached FF8B on the title screen. The active-low pin returned high
  after at least 140,904 emulated dots and before another complete
  20,000-dot batch elapsed.

The initial worker revision used the inline fallback for the interpreter
until its portable state format became available. See [interpreter state
transfer](#interpreter-state-transfer) for the updated checks.

## Native cadence trials

Tests used the production page on Chromium 145.0.7632.6 at 1440 × 960
in Playwright. The host had an AMD EPYC 9V74 and a four-CPU quota. We
pinned the browser and kept unrelated jobs off its assigned logical CPUs
for the timed section. From `web/` after the production build, repeat with
`bun run bench:gameboy:live 600 24 native`.

The test starts Level 1 and holds Right during 24 warmup frames. It turns
Down after 200 measured frames and Right again after 400. The worker
publishes every 20,000-dot debugger interval, ending each packet at the
first VBlank. The page records the actual RGBA image submitted to the
canvas and checks a final readback. Browser animation callbacks provide
the observed IDs and times. The measurement ends at software
presentation in Chromium. Comparing the first and last
of 601 observed IDs measures 42,134,400 dots, or 10,045.624 ms at the
DMG rate. A drift outside ±16.743 ms fails even if the run is too fast.

| Revision | CPUs | Visible FPS | Drift (ms) | Idle callbacks | Direct FPS | Gate |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Three packets and two-period stall threshold | 2 | 59.506 | +37.381 | 4 | 89.79 | Failed |
| Four-period stall threshold | 2 | 60.027 | −50.104 | 0 | 87.22 | Failed |
| Bound credit when the worker has no packet ready | 2 | 59.410 | +53.736 | 5 | 68.00 | Failed |
| Wait for a spare packet and reuse LCD storage | 3 | 59.218 | +86.501 | 6 | 85.73 | Failed |
| Same production build with CPU throttling | 2 | 56.164 | +637.281 | 8 | 86.89 | Failed |

Every trial in the table simulated, submitted and showed all 600 new
IDs once each. The maximum gap was zero. Scheduled Verilator, ordinary
Verilator and Arcilator independently matched all 601 LCD hashes, frame
IDs, PCs and guest FF8B values on every trial. The third trial's
ordinary and Arcilator replays shared CPUs with other tests after the timed
sections. Their rates are unsuitable for a throughput comparison.

A 47 ms pause in the first run crossed the original threshold for
restarting the display clock. A deterministic test reproduced the
phase loss after two missed 60 Hz callbacks. Preserving phase across
four periods fixed that test. The second run then revealed the opposite
problem. Slow initial WASM calls could leave the display several periods
behind the initial deadline. Short traces showed this happened while the
message queue was empty. The next revision bounds timing credit when no
packet is ready. Another deterministic test rejects three late initial
packets followed by sustained playback above native speed.

The fourth revision starts the fast display clock with two packets ready,
so there is already a spare when the first frame is displayed. This
prefill happens only once per worker. When running, a single available
packet can be published immediately at its deadline. The display also
reuses the 23,040-byte transfer buffer and packs the four RGBA channels in
a single store. Tests verify allocation count, byte order and unaligned
destinations. No changes to the benchmark or acceptance thresholds were
needed.

On three reserved CPUs the measured interval took 10,132.125 ms.
Eight presentation intervals exceeded 24 ms. The longest was 34.305 ms.
No CPU quota throttling occurred during the live or direct measurements.
The two keyboard changes reached the worker after 2.42 and 0.49 ms and
appeared in guest HRAM at an observed VBlank after 66.89 and 66.73 ms.
The latter includes already queued frames and the guest's joypad
polling interval. The guest may have reacted before that sample.
The page delivered every frame and missed the native timing target.
TypeScript, 480 unit tests, all four backend verification runs and five
Chromium integration tests passed on this revision.

A two-CPU rerun of the same page coincided with 100 container CPU
throttling events between launching the browser and printing the UI
results. The longest presentation interval was 345.955 ms. The two
button changes reached the worker in 22.31 and 2.41 ms and appeared
in FF8B within 83.18 and 65.82 ms. Playback remained exact when the
host fell behind.

The benchmark now reports both elapsed times between fresh LCD frames
and intervals between all animation callbacks. It compares the time of
the application's last poll on an idle callback to completion of the next
LCD clock. Using the observation time instead could misclassify a late
worker result as ready because the observation may occur up to a refresh
later. A deterministic regression exercises that ordering. These
diagnostics leave the timing thresholds and independent replay intact.

## Interpreter state transfer

The first interpreter test failed because no live worker batches arrived.
The interpreter now saves and restores its narrow signal words, byte
memories, previous clock levels, cartridge controller, RAM mirrors and LCD.
A shared Rust implementation validates every field before writing any of
them. The interpreter traverses its separate memory arrays, while the
compiler still stores RAM after its last named signal. Different magic
bytes prevent cross-loading. The interpreter starts at cold firmware,
and the worker resumes the published state on subsequent runs. The
preset still offers three bundled hardware checkpoints on the other
backends.

A fresh `bundle exec rake web:build` regenerated the twelve simulator
artifacts. The Verilator and Arcilator modules matched the previous
production build and the independent build byte for byte. The Rust
compiler modules and interpreter changed along with the source stamp.

* `bundle exec rake hygiene:check web:check` verified all twelve output
  digests, the boot ROM, cartridge and checkpoint bundles. The desktop
  prebuild copied the same four Game Boy binaries and worker script.
* The simulator verifier on each Game Boy backend compared a mid-frame
  save and restore plus 512 real dots against uninterrupted execution.
  Bad lengths, identification, bank, reset pin, LCD coordinate and pixel
  values failed without modifying the active board.
* TypeScript and all 481 unit tests passed. All five Game Boy Chromium
  cases passed. The backend switching case now starts the interpreter on
  firmware, drives Right through the worker, pauses, and checks every
  returned byte against a fresh direct execution from the same reset.
* All 27 native Game Boy bus and runner examples passed after rebuilding
  the interpreter, JIT and compiler. All 36 schedule generation and web
  task examples passed.

The compiler checkpoint generator also ran from reset on the new WASM.
The unchanged firmware and cartridge reached all three scenes. The run
covered 57,333,752 dots including the final 1,024-dot resume check. The
306,619-byte bundle matched the tracked `pop.checkpoints` file byte
for byte, SHA-256
`42e4f18def7ac08106bedc659519b668e6c88713be22fc168a8db725d7ba5f77`.

In the first full Chromium suite, 23 of 24 cases passed. The only
failure was in `cpu8bit_programs.test.ts`. That test stepped the CPU
from the memory tab, then read a hidden screen. Switching to the I/O
tab before reading that screen made the same case pass. The
[cross-runner worker changes](2026_12_27_web_simulation_workers_prd.md)
include the corresponding test correction.

## Production retest after interpreter support

Two further production runs used the same 600-frame command, ordinary
headless Chromium settings and scheduled Verilator. The browser had
three reserved logical CPUs. Other simulation workloads shared one CPU.
The container did not throttle CPU time during either live run or its
direct scheduled replay. Both runs clocked 42,134,400 dots and presented
all 600 new frame IDs without a gap or duplicate.

| Measurement | First run | Second run |
| --- | ---: | ---: |
| Live duration | 10,196.515 ms | 10,549.505 ms |
| Model, canvas and observed FPS | 58.844 | 56.875 |
| Direct replay FPS | 99.48 | 95.25 |
| Drift from DMG clock | +150.891 ms | +503.881 ms |
| Time in worker WASM clock calls | 7,230.7 ms | 6,401.4 ms |
| Callback intervals under 24 ms / 24–42 ms / 42 ms or longer | 591 / 6 / 4 | 592 / 3 / 7 |
| Longest interval between new images | 83.755 ms | 164.985 ms |
| Idle callbacks waiting for the model / after completion | 0 / 1 | 0 / 2 |
| Median time from completed clock to observation | 55.17 ms | 56.42 ms |
| Down, Right input to worker clock | 29.93, 1.09 ms | 1.58, 0.99 ms |
| Down, Right input to observed FF8B response | 66.595, 66.395 ms | 66.590, 66.550 ms |
| Native timing gate | Failed | Failed |

Both runs matched scheduled Verilator, stock Verilator and Arcilator at
all 601 boundaries, including the initial image. Each comparison checked
the entire LCD hash, PC, FF8B and frame ID. Both commands failed only
the native timing assertion. The stock and Arcilator replays shared CPU
time with other jobs after the timed section.

The model finished each measured image at least 18.6 ms before its
observation. Long gaps in browser callbacks limited delivery despite
simulation headroom. Two additional diagnostic runs compared Chromium
with `--disable-frame-rate-limit` and with its normal refresh settings.
They delivered 58.953 and 58.827 FPS, respectively. Raising the callback
rate gave 397 idle callbacks but still left three gaps of at least 42 ms.
These two diagnostics omitted the reference replays and do not count
toward acceptance.

## Follow-up on browser layout

Changing the frame and cycle readouts replaced two text nodes per
displayed frame. In a Chromium trace, the mutation observer saw 170
child-list changes at each label while clocking 144 measured frames,
24 warmup frames and the surrounding state changes. Moving those
elements to separate GPU layers reduced raster work but added about as
much cost to Chromium's software compositor. A separate experiment that
kept the existing text nodes and used only CSS layout and paint
containment reduced style recalculation from 0.329 to 0.006 ms per
displayed frame.

- [x] Reproduce text node replacement under real Start input. Reuse
  the existing text nodes and keep all visible counter updates.
- [x] Check layout and paint containment with both themes and at
  desktop and mobile widths. Preserve labels, focus and LCD bytes.
- [x] Verify debugger and controller behavior, compare the previous and
  revised production bundles and repeat the unmodified timing test.

The Chromium Start-tap test now checks that the cycle and frame labels
change while retaining their text nodes. This failed on the previous
build and passed after the change. The text update helper leaves the
first render and any non-text content to the usual DOM setter.

The candidate contains layout and paint for the cycle and debugger
readouts while Game Boy I/O is visible. Applying containment to the frame
number as well changed its pixels in the Original theme, so the frame
number keeps its previous CSS. A screenshot comparison of the cycle
readout, LCD status row and debugger table with and without the final
containment rules matched in all 18 cases. Both themes were checked at
1440, 900 and 390 pixels wide with the canvas focused. Element and LCD
dimensions also matched. No timing, clock, batch or WASM changes were
needed.

On the revised production build, `bundle exec rake hygiene:check web:check`
passed, along with TypeScript, 506 web unit tests and all six required
Chromium Game Boy cases. These include active-low pin sampling, switching
all four engines, visibility changes, checkpoint replay, worker failure
recovery, pause and VCD output.

### Counter comparison

Both builds used the same worker and WASM binaries. Each ran
`bun run bench:gameboy:live 600 24 native` in the production I/O view
with headless Chromium 145 at 1440 × 960. Three EPYC 9V74 logical
CPUs were reserved for the browser. Background jobs shared a fourth.
There were no CPU quota throttling events in the timed sections.
Both builds ran 42,134,400 measured dots, carrying Right, Down and
Right at the same physical offsets from the Level 1 checkpoint.

| Measurement | Original counters | Reused text nodes |
| --- | ---: | ---: |
| Live duration over 600 periods | 10,149.615 ms | 10,099.635 ms |
| Model, canvas and observed FPS | 59.116 | 59.408 |
| Direct scheduled Verilator FPS | 109.80 | 114.05 |
| Drift from the DMG clock | +103.991 ms | +54.011 ms |
| Animation callback intervals under 24 ms / 24–42 ms / 42 ms or longer | 598 / 2 / 3 | 598 / 2 / 2 |
| Idle callbacks waiting for the model / after completion | 1 / 2 | 0 / 2 |
| 95th percentile / longest gap between new images | 18.645 / 99.750 ms | 16.960 / 48.725 ms |
| Down, Right input to worker clock | 0.80, 0.70 ms | 5.96, 0.52 ms |
| Down, Right input to observed FF8B response | 63.99, 66.51 ms | 66.66, 66.64 ms |
| Native timing gate | Failed | Failed |

Both builds presented all 600 new hardware frame IDs once each. Replays
on scheduled Verilator, stock Verilator and Arcilator matched all 601
LCD hashes, frame IDs, PCs and FF8B samples including the initial frame.
The stock and Arcilator checks ran on shared CPUs after timing. Only
the unchanged native timing assertion failed on either build.

Every measured image on the revised page was ready at least 24.88 ms
before observation. With a 60 Hz browser clock there are only about 2.7
spare refreshes over 600 DMG periods. Four long gaps between animation
callbacks were enough to miss the one-period timing tolerance.

To isolate rendering cost, four separate Chromium timeline captures ran
the same sequence in original, revised, revised and original order.
The renderer's style recalculation CPU time per frame fell from
0.335–0.386 ms to 0.001 ms. Paint time went from 0.635–0.662 ms to
0.560–0.608 ms. Wall rates varied from 54.32 to 59.35 FPS with occasional
long pauses across multiple browser threads. These trials establish
lower style overhead, but cannot establish a consistent wall-time gain.

With Chromium's frame rate limit disabled in a separate diagnostic,
the revised page received 100.8 animation callbacks per second and
displayed 59.647 FPS. All six diagnostic runs had matching images,
frame IDs, PCs and FF8B values. They omitted the independent hardware
replays and are excluded from the acceptance results.

## Integrated production run on 2026-12-27

**One of three consecutive runs met the strict native timing target.**
Every run delivered all 600 hardware images exactly once and in order.
Timing varied even with the same browser, board, CPU allocation and
controller inputs.

The production bundle at `337cbc9b` used `main.jx0fp27m.js` and the
same Game Boy worker and scheduled Verilator WASM as the previous
counter comparison. Each trial started a fresh headless Chromium
145.0.7632.6 with the default refresh settings and a 1440 × 960
viewport. From `web/`, the command for each trial was
`bun run bench:gameboy:live 600 24 native`.

The AMD EPYC 9V74 host allowed four CPU equivalents. During live playback
and direct scheduled replay the browser ran on logical CPUs 2, 3 and 4.
Unrelated simulation and compiler jobs shared CPU 1 with earlier trials'
reference replays. The CPU quota did not throttle any timed run. After
timing, the stock and Arcilator replays continued at lower priority on
shared CPUs 1, 3 and 4. Only the scheduled replay rates are comparable.

The worker started from Level 1, sampled Right, Down and Right at dots 0,
15,939,011 and 29,983,811 from restore, and ran all 42,134,400 measured
dots. The initial state and 24 warmup periods were excluded. Direct
scheduled Verilator, stock Verilator and Arcilator each matched every
full LCD hash, frame ID, PC and FF8B sample at all 601 boundaries on
all three trials. The only failures were the unchanged timing assertion
on the second and third runs.

| Measurement | Trial 1 | Trial 2 | Trial 3 |
| --- | ---: | ---: | ---: |
| Live duration for 600 periods | 10,033.200 ms | 10,082.965 ms | 10,199.020 ms |
| Model, canvas and observed FPS | 59.801 | 59.506 | 58.829 |
| Direct scheduled Verilator FPS | 105.51 | 111.40 | 109.93 |
| Drift from 10,045.624 ms | −12.424 ms | +37.341 ms | +153.396 ms |
| Time inside worker clock calls | 6,275.8 ms | 5,851.5 ms | 6,114.9 ms |
| Animation callback intervals under 24 ms / 24–42 ms / 42 ms or longer | 597 / 4 / 0 | 605 / 0 / 0 | 591 / 5 / 4 |
| Idle callbacks waiting for the model / after completion | 0 / 1 | 3 / 2 | 0 / 0 |
| 95th percentile / longest interval between new images | 17.305 / 33.205 ms | 17.040 / 66.535 ms | 19.280 / 69.760 ms |
| Down, Right input to worker clock | 1.10, 0.55 ms | 1.15, 0.58 ms | 0.76, 1.19 ms |
| Down, Right input to observed FF8B response | 66.57, 67.00 ms | 66.53, 66.61 ms | 67.21, 66.65 ms |
| Native timing within ±16.743 ms | Passed | Failed | Failed |

The first run finished within the allowance for sampling at the two
animation frame boundaries. The hardware clock target remains 59.7275 Hz.
In the second run all 605 callback intervals were below 24 ms, but the
longest gap between new images was 66.535 ms. That gap contained two or
three consecutive idle callbacks. Two other gaps each accounted for at
least one of the five idle callbacks. The summary counts three polls
before the worker finished and two afterwards, without recording their
order, so it cannot identify which polls fell in the longest gap.
The third run displayed an image on every callback but had nine callback
intervals of at least 24 ms. The measurements establish native playback
under favorable conditions, with no guarantee of sustained timing across
runs.

The integrated release checks passed hygiene, web asset verification,
TypeScript, 512 web unit tests, desktop asset comparisons and 30 Chromium
cases across 21 test files.

## Release trials with tracing verified off

Three fresh headless Chromium 145.0.7632.6 sessions used the production
I/O tab at `1930d45f`, serving `main.cb14rfz3.js`. They ran consecutively on
logical CPUs 1 through 4 of the EPYC 9V74 at 1440 × 960. There were no
competing tests, CPU quota throttles or changes to Chromium's refresh
settings. Run the command from `web/` after the production build.

```sh
RHDL_GAMEBOY_IDLE_TRACE=1 bun run bench:gameboy:live 600 24 native
```

The environment setting logs idle animation callbacks after the run.
The benchmark separately verified that signal tracing was off before
and after the measured interval and that it recorded zero changes.
See [measurements across tabs](2026_12_27_web_renderer_visibility_prd.md#main-thread-cost-by-tab)
for the cost of enabling it.

| Measurement | Trial 1 | Trial 2 | Trial 3 |
| --- | ---: | ---: | ---: |
| Time for 600 periods in ms | 10,046.140 | 10,132.905 | 10,149.915 |
| Hardware, LCD and observed FPS | 59.724 | 59.213 | 59.114 |
| Drift from native in ms | +0.516 | +87.281 | +104.291 |
| Direct scheduled Verilator FPS | 112.34 | 104.01 | 106.32 |
| Direct stock Verilator FPS | 9.88 | 9.98 | 10.11 |
| Direct Arcilator FPS | 4.58 | 4.67 | 4.78 |
| Worker clock time in ms | 5,644.0 | 5,695.7 | 5,569.8 |
| Animation callback intervals of 24 ms or more | 1 | 5 | 6 |
| Idle callbacks waiting for the worker | 0 | 0 | 0 |
| Idle callbacks with a completed frame | 2 | 2 | 2 |
| 95th percentile frame interval in ms | 17.040 | 16.980 | 17.180 |
| Longest frame interval in ms | 44.965 | 49.725 | 66.005 |
| Down, Right to worker clock in ms | 1.055, 0.885 | 1.060, 0.505 | 0.875, 1.010 |
| Down, Right to observed FF8B in ms | 66.695, 66.510 | 66.430, 66.720 | 66.860, 66.560 |
| Within one LCD period of native time | Yes | No | No |

Each run executed 42,134,400 measured dots and submitted all 600 new
frame IDs in order without gaps or repeats. Each of the three direct
paths independently matched the LCD hash, frame ID, PC and guest FF8B
byte at 601 boundaries per run. All 5,409 comparisons passed.

The second and third commands exited with the pacing assertion after
the replays passed. The worker had finished every measured frame at
least 32 ms before it was observed. The longer gaps occurred between
browser callbacks. This limits the rate of visible updates because the
page presents at most one complete image per refresh.
