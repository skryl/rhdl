# Handwritten Game Boy in the web simulator

Status — Completed 2026-12-27

## Context

The Game Boy preset compiles the handwritten Ruby hierarchy through CIRCT. Its
runner exposes a dot clock, joystick pins and a 160 × 144 LCD. The original
preset shipped only the boot ROM and disabled I/O. The CPU and graphics regressions
exercise the repository's Prince of Persia cartridge outside the browser.

## Goals and non-goals

Selecting Game Boy loads Prince of Persia and displays the live hardware LCD.
Support all eight buttons with a keyboard and simultaneous pointer contacts.
Keep debug, stepping, reset, cartridge selection and switching systems usable.
Retain the global default runner. Audio, color mode and changes to the imported
hardware are out of scope.

## Phased plan and exit criteria

1. **Assets and board.** Reproduce the disabled preset and absent cartridge.
   Generate the web fixtures from the existing boot and game files. Check the
   programmed ROM, pin polarity, reset sequence and framebuffer through the
   shipped WASM. Exit when generated and packaged assets work offline.
2. **Clock, LCD and controls.** Demonstrate the generic I/O path cannot render
   or drive the board. Add a hardware-specific view with bounded clock batches,
   pixel rendering and input ownership. Exercise keyboard chords, touch, focus
   loss, pause, reset and switching runners. Exit on unit and browser tests.
3. **Startup and repeatability.** Measure cold boot time. If needed, start the
   default cartridge from a reproducible checkpoint of the same hardware, allow
   a complete cold boot, and reject mismatched checkpoints. Check real CPU,
   LCD and input changes across restore, including an independent continuation.
   Exit when a new user can reach and interact with the game without waiting
   through millions of simulated boot clocks.
4. **Browser comparison.** Include the handwritten hardware on Arcilator and
   Verilator. Start from the same RHDL-generated MLIR and share the Rust
   cartridge and LCD bus. The two additional modules must implement the web
   runner interface, resume their own verified native state, and support the
   same visible LCD, joypad and memory actions. Compare equal simulated work
   in Chromium after warmup, separating execution from presentation. Reject
   runs on divergent hardware state. Keep the comparison repeatable.
5. **Delivery.** Run the bundled application against the shipping simulator,
   check the other runners, document controls and speed, and verify binaries.
   Exit on the web and CLI regression suites and CI checks.

## Acceptance criteria

* The default Game Boy cartridge is the existing Prince of Persia image.
* LCD pixels and input levels come from and go to the handwritten circuit.
* Browser tests can reproduce launch, interaction, reset and runner changes.
* A local cartridge can replace the default and the default can be restored.

## Risks and mitigations

The simulator is slower than real time. Bound each slice, keep the page
responsive and report the hardware progress. Tie any fast start to the actual
design and ROMs. Keep a cold boot path. Release contacts on blur and teardown
and avoid intercepting editor or debugger shortcuts. Check other runners in the
same browser session.

## Implementation checklist

- [x] Assets and board
- [x] Clock, LCD and controls
- [x] Startup and repeatability
- [x] Browser comparison
- [x] Delivery

## Verification log

* The original preset disabled I/O and had only the boot ROM. The packaging
  and I/O tests now check the cartridge, display, keyboard and selected core.
* The live Rust compiler WASM drove a test program reading both FF00 groups
  and drawing an alternating 160-pixel row. The browser tests cover key chords,
  pointer capture and release, stepping, invalid assets and runner changes.
  The direct link starts the selected runner. The global preset stays unchanged.
* The browser initially yielded on every repaint. In the loaded test environment
  this left the simulation idle for most of the run. Bounded clock tasks with
  a separate readout cadence keep inputs responsive. Tests cover stale work,
  breakpoints within a batch, stopping before a step, and restart during a step.
* The debugger was also rewriting unchanged attributes and status text. Two
  focused tests caught redundant writes. An observer on the main document
  recorded 1,078 mutations over 15 Level 1 frames before the change and 88
  after it. The debugger still samples at the same cadence.
* Pinned Arcilator rejected an array-typed constant while lowering the 16-byte
  wave RAM preset. Its input preparation now casts initialized array registers
  and their reset values to integers of the same width. Source MLIR and the
  Verilog export were byte-identical before and after the fix. All 28 tooling
  tests passed, including the new case for reset data, symbols, unique SSA
  values and public register names.
* The native bus tests initially retained a previous cartridge bank, video
  state and stale RAM on reset. All 18 cartridge tests passed on interpreter,
  JIT and compiler after the fix. The web board also replaces unused banks
  with 0xff when loading a smaller cartridge.

## Checkpoints and input verification

The [gameplay regression](2026_12_26_gameboy_import_gameplay_prd.md)
supplies the cold boot sequence through the New Game door. The browser saves
the title only when the guest starts polling the joypad and lets the Prince
land with the buttons released before saving Level 1. The earlier save at
51,855,248 dots showed the Prince falling and ignored both Right and Down.

All three save positions are in VBlank at LY 148. The table gives the
starting PC, a one-frame button hold and the number of frames from restore
to the verified response.

| Scene | DMG dots | LCD frame | PC | Button | Guest FF8B | Response |
| --- | ---: | ---: | --- | --- | --- | ---: |
| Title | 31,911,640 | 439 | `0214` | Start | `08` | 2 |
| New game menu | 39,425,600 | 546 | `1167` | Right | `10` | 7 |
| Level 1 | 57,332,728 | 801 | `108a` | Down | `80` | 6 |

Verilator, Arcilator and the compiler each restored all three positions,
read the expected FF8B bytes and matched every post-release LCD pixel in
the hardware reference. The guest reads Right 42 dots after the menu save.
At Level 1 the first input replaces the level label with the timer. The next
pose distinguishes a crouch from a run. While playing, the UI stretches
a short tap to two frames plus a scanline because consecutive title-screen
polls can be 140,484 dots apart. Pause and loss of focus release the inputs.

The files contain circuit data and the host bus, excluding ROM images. Each
backend uses its own format. The bundle checks SHA-256 for the generated IR,
firmware, cartridge and payload. A bad match returns to cold boot. Each save
must reproduce 1,024 more dots on an independent instance. The Verilator
files generated at `-O2` and production `-O3` also matched byte for byte.
A separate compiler run from power-on through dot 57,333,752 reproduced
all 306,619 bytes of its bundle. All four WASM engines, including the
interpreter, ran the first 1,000 dots of the original firmware and the
separate joypad and LCD diagnostic. Only the three backends in the table
support saves.

| Backend | Bundle bytes | SHA-256 prefix |
| --- | ---: | --- |
| Verilator | 173,410 | `815b8a124710a89a` |
| Arcilator | 170,728 | `4025cc5725252d93` |
| Compiler | 306,619 | `42e4f18def7ac081` |

## Browser comparison

The benchmark loaded the production bundle in headless Chromium
145.0.7632.6 at 1440 × 960 on 2026-12-27. It used a dedicated logical CPU
on a shared host. Other jobs ran on separate CPUs under the same four-core
quota. The rates below are medians of three six-frame samples on Level 1
after warmup. Each DMG frame takes 70,224 hardware dots.

| Engine | Direct WASM frames/s | Live UI frames/s |
| --- | ---: | ---: |
| Verilator | 5.06 | 2.38 |
| Arcilator | 2.62 | 0.97 |
| Compiler | 1.33 | 0.61 |

Direct timing used batches of up to 4,096 dots and excluded hashing.
All three engines agreed on the PC, frame counter and every LCD byte
at six checkpoints, including the response to Down. Both timed runs
started with no buttons held. The UI measurement counted completed
hardware frames in the normal Run loop with input, display and debugger
updates enabled. These are machine-dependent rates. Verilator was fastest
in both measurements and is the Game Boy default. Even it ran well below
the original hardware's 59.7 frames/s, so users can choose an interactive
save or opt into the full power-on sequence.

## Delivery checks

The complete WebAssembly build took 20 minutes on one logical CPU
under load. Repository hygiene, the 48 Ruby build and tooling examples,
TypeScript checks and 457 Bun unit tests passed. `web:check` regenerated
five designs and verified the production copies of all 12 simulator
modules, the firmware, the game and the three checkpoint bundles.

A second build used a `git archive` of commit `6bdbfb93`, installed Bun
dependencies and the same external reference checkouts and toolchain.
After removing the archived simulator binaries and build stamp, a fresh
`bundle exec rake web:build` took 10 minutes 44 seconds on two logical
CPUs. The SHA-256 digests of all 12 modules and the stamp matched the
first build.

All 21 Chromium integration tests passed in 18 minutes 36 seconds.
The three Game Boy cases covered displayed pixels after pressing Start,
keyboard and pointer input, invalid checkpoint recovery, loading a
local cartridge, switching hardware engines and leaving Game Boy.
The remaining tests included Apple II, 8-bit CPU, MOS6502 and RISC-V
runners, xv6 shell input, terminal, editor and schematic interactions.
The CI job installs Chromium and requires it for the Game Boy cases.

The first [hosted job](https://github.com/skryl/rhdl/actions/runs/52050677398/job/160940742758)
failed before launching the browser. The moving Ubuntu image had reached
26.04, for which Playwright 1.58.2 has no Chromium headless shell entry.
The installer reproduced that error locally with the same platform ID.
The test job now pins Ubuntu 24.04, whose install plan resolves the shell
and system dependencies. The three required Chromium cases passed locally
again after the workflow edit.

[CI on `d00747d9`](https://github.com/skryl/rhdl/actions/runs/52089271430)
subsequently passed all 15 required Chromium cases and 520 web unit
tests. The job also checked the 12 distributed WASM files against
fresh builds of the hardware designs. See the
[native timing report](2026_12_27_gameboy_native_clock_prd.md) for the
later Verilator clock, worker and live input replay measurements.

## Reproduction

See the [web simulator guide](../docs/web_simulator.md#game-boy-checkpoints)
for controls and [Game Boy guide](../docs/gameboy.md) for the hardware
replay. With Bun installed, run these checks from the repository root.

```sh
bundle exec rake hygiene:check web:check
bundle exec rake 'bench:web[gameboy,3]'
(cd web && RHDL_REQUIRE_CHROMIUM=1 bun test test/integration/gameboy_runner.test.ts)
```

The benchmark and browser test require Playwright's Chromium. To reproduce
the saves from the original firmware and game, use the following commands.
Each command accepts an optional output filename after the backend name
to compare against the shipped file without replacing it.

```sh
bun web/tools/generate_gameboy_checkpoints.ts verilator
bun web/tools/generate_gameboy_checkpoints.ts arcilator
bun web/tools/generate_gameboy_checkpoints.ts compiler
```
