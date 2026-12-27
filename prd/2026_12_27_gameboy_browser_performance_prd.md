# Game Boy browser throughput

Status — Completed 2026-12-27

## Context

The [browser runner](2026_12_27_gameboy_web_runner_prd.md) simulates the
handwritten Game Boy with its real firmware, cartridge, bus, LCD and joypad.
The original Chromium comparison found Verilator fastest at 5.06 direct
and 2.38 live hardware frames per second on a loaded host. Its live metric
counted completed frame periods, without checking actual LCD presentation.

## Goals and non-goals

Deliver 30 complete, consecutive DMG frame periods per wall second in the
production browser on the handheld's fastest supported backend. Preserve
normal controls, display, debugger, resets and exact stepping. Keep all
existing backends selectable. Exclude startup and checkpoint loads from
the timed interval. Every simulated frame must advance through 70,224
hardware dots. No prerecorded gameplay, frame duplication, hidden skipping,
cartridge-specific fast paths, replacement emulators or synthesis shortcuts
that discard circuit behavior.

## Plan and exit criteria

1. **Measure.** Reproduce the shortfall on the production build and profile
   simulation, scheduling and rendering separately. Compare the completed
   hardware frame periods, canvas updates and visible frame IDs while using
   the joypad. Exit with a repeatable baseline and a benchmark that catches
   missing or repeated presentations.
2. **Hardware execution.** Identify expensive schedule and evaluation work
   in the fastest existing engine, then optimize while retaining the actual
   hardware hierarchy and state. Start with the stock Verilator baseline.
   Check reset, cartridge transactions, LCD, RAM, input changes, restores,
   arbitrary batch boundaries and debug stepping against the original.
   Exit with faster real simulation and documented differential checks.
3. **Presentation.** Measure UI overhead and missing LCD frames before
   changing the clock and paint schedule. Preserve explicit debug stepping,
   controls and breakpoints. Exit on presentation and input tests in
   Chromium with the production bundle.
4. **Delivery.** Validate a cold build and full-frame equivalence, run the
   web, browser and relevant native suites, and document reproducible
   benchmarks, support and limitations. Check in the measured artifacts.

## Acceptance criteria

Count only completed distinct hardware frame numbers from the board,
presented to the live canvas in order. Record both direct and end-to-end
rates, warmup, duration, host conditions and checksums under real controls
at Level 1. Target at least 30 presented frames/s sustained. Label any
new execution method accurately. Preserve the independent reference and
validate all existing saves and selectable backends.

## Risks and mitigations

Shared CPU load affects wall rates. Pin comparison runs to the same CPU,
report contention and repeat on a quieter host. Never count checkpoint
loads or repeated presentations as hardware progress. Recheck state at
sensitive transitions, use independently generated reference data and
verify nondefault configurations. Keep hardware source and firmware
unchanged. A faster simulator may outpace debugger or LCD updates, so
measure actual presentation separately.

## Implementation checklist

- [x] Repeatable production baseline and frame checks
- [x] Faster hardware execution and differential tests
- [x] Responsive UI and ordered LCD presentation
- [x] Cold build, regression gates and performance report

## Measurement and diagnosis

The live benchmark starts a real Chromium page at 1440 × 960 and resets
the selected engine to Level 1. It drives Right, Down and Right through
the focused LCD's keyboard handlers. After warmup, it measures elapsed
wall time between animation callbacks that observed distinct submitted
LCD frames. The benchmark records hardware frame IDs and clock counts,
each LCD image, PC and guest joypad byte at FF8B. A fresh board replays
the actual pin transitions at the exact dot offsets. Timing of that
direct replay excludes hashing and validation. Independent Arcilator
replay checks the same points outside both timed sections.

On the starting commit `63f568df`, `bun run bench:gameboy:live 24 6 30`
failed the throughput assertion. The loaded Linux host ran Chromium 145 on
one shared AMD EPYC 9V74 CPU. Verilator delivered 2.27 observed frames/s,
5.43 direct, and all 25 samples matched Arcilator. The browser CPU profile
attributed most simulation work to Verilator's per-edge model evaluation.
A first faster simulation exposed a presentation bug. Chromium received
36 distinct LCD submissions but saw only 19 on animation frames.

The new live batch mode stops at the next rising LCD sync edge. A clock
task may advance the circuit while the previous canvas is being painted.
If it reaches another VBlank first, hardware waits with its frame intact
until the browser can present it. Exact stepping and breakpoints still
operate at the requested dot. The UI tests failed before this change and
now cover both overlap and cancellation after changing boards.

Chromium's software compositor also re-blurred two nearly opaque panels
for every update. In a heavily contended 18-frame profile, that renderer
spent about 63 ms of CPU per paint. Keeping the original gradients without
the extra blur only while Game Boy I/O is visible dropped the cost to about
5 ms. The LCD has its own compositing layer. The debugger and status
controls remain visible and use the same requested update intervals.

## Hardware execution

Verilator 5.032 produces the C++ model and a flattened JSON tree from the
same handwritten hardware export. The Ruby pass interns the unsigned
expression graph, specializes stable DMG inputs and groups equivalent
hardware control conditions. The generated schedule uses the actual
Verilator register fields and RAM. A complete transition handles less
frequent events such as writes and interrupt entry. The ordinary model
handles reset, unsupported pin configurations, explicit single steps,
the first low phase and final settling. Both modes use the Rust cartridge
and LCD bus. The new checkbox selects ordinary evaluation without changing
boards, firmware, game state or the saved-state format.

The first 16 Ruby graph and schema checks pass, including duplicate
writers, unsupported clock edges, missing state, gated read width and
one-bit control assumptions. ABI tests alternate clock schedules from
the same point and compare the complete serialized hardware state across
irregular batches, pin changes, bank writes, direct memory access, DMA
and reset. A cold Verilator run through 57,332,728 dots generated the
existing 173,410-byte checkpoint bundle byte for byte. Its SHA-256 is
`815b8a124710a89a2de742d4040f6dc85bb15243c2ea74dac1c11c4c8d131888`.

## Production checks

The first production run pinned Chromium 145 to logical CPU 2 alone on
Linux, AMD EPYC 9V74. Other simulations occupied this host under a shared
four-core quota. The browser kept controls and the normal debugger visible.
All 600 periods after 24 warmup periods advanced exactly 42,134,400 dots
and produced 600 distinct canvas updates observed at animation callbacks.
The published frame sequence exactly matched all 601 boundary samples
under scheduled Verilator, ordinary Verilator and Arcilator. This single
CPU missed the 30 FPS target, averaging **29.57 FPS** over 20.292 s.
WASM calls took 11.864 s. The remaining 8.428 s included queueing, painting
and debugger updates. The separate direct rates were 63.28, 6.64 and
3.33 FPS respectively.

A shorter single-CPU run during concurrent compilation also kept all 180
frame periods, with 181 matching boundary samples on all three paths. It
delivered only 21.98 FPS over 8.188 s. There were 236 animation callbacks
without a new image. Of the 180 update intervals, 35 were below 24 ms,
71 were at least 24 ms and below 42 ms, and 74 took 42 ms or longer.
Neither the simulation rate alone nor a count of repaint callbacks
establishes the visible frame rate.

A fresh build of all 12 WASM modules produced the identical measured
Game Boy Verilator and Arcilator binaries. Their SHA-256 prefixes are
`7907e596b5c0` and `daa21f698385`. The first full web unit test exposed
three bootstrap paths with a simulator lacking the optional schedule
selector. Treating the selector as a capability fixed these tests. The
28 affected initialization checks and all 465 web unit tests passed.

The final regression run at this milestone passed all 36 Ruby build and
schedule examples, 27 native Game Boy bus and runner examples, hygiene
checks, `web:check`, TypeScript checks, all 465 Bun unit cases and all 21
Chromium integration cases. The latter included both RISC-V shell tests.
The browser test environment required Chromium, with no skipped cases.

### Two-core production result

Run `bun run bench:gameboy:live 600 24 30` from `web/` after
`bundle exec rake web:check`. With Chromium 145.0.7632.6 on logical CPUs
2 and 3 of the same Linux host, no other workloads on those CPUs and no
cgroup throttling over the measured interval, the page delivered **45.01
FPS**. It simulated, submitted and observed all 600 distinct frame periods
in 13.330 s. Exactly 42,134,400 dots ran, with zero omitted or repeated
IDs. The 24 warmup periods and the first boundary sample preceded timing.

The live hardware calls used 8.123 s, or 13.54 ms per frame. Queueing,
browser work and waiting for presentation took a combined 5.207 s, or
8.68 ms per frame. There were 169 additional animation callbacks without
a new frame. Of the 600 update intervals, 427 took under 24 ms, 163 took
24 to under 42 ms, and 10 took 42 ms or more. The 95th percentile was
35.71 ms and the longest was 176.46 ms. The two control changes reached
the pins in 3.85 and 4.24 ms, and the guest response became visible in
63.29 and 34.32 ms respectively. The separate direct replay reached
74.20 FPS.

All 601 boundary observations matched fresh executions of scheduled
Verilator, ordinary Verilator and Arcilator byte for byte on LCD data,
frame ID, PC and FF8B. The ordinary Verilator and Arcilator replays ran
at 8.24 and 4.00 direct FPS. The two-core test passed the 30 FPS goal.
Keeping simulation and rendering on the main thread still limits the
live rate below native DMG timing.
