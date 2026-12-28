# RHDL IR Web Simulator (p5.js + WASM)

This app runs RHDL designs in the browser via WebAssembly and renders live VCD waveforms with p5.js.

[Open the simulator](https://skryl.github.io/rhdl/) for the default Apple II
or [start Prince of Persia](https://skryl.github.io/rhdl/?runner=gameboy)
on the [Game Boy runner](#game-boy-runner). The hosted app uses precompiled
simulators. See [Build pipeline](#build-pipeline) to work from a checkout.

## Features

- Load a saved `.rhdp` plan or a legacy runtime JSON file
- Select a backend (Interpreter, Compiler (AOT), Arcilator or Verilator) for supported designs
- Preconfigured runner presets (Generic, CPU, MOS 6502, Apple II, Game Boy, RISC-V xv6 and Linux)
- One-click Apple II runner setup (IR + ROM load)
- Game Boy LCD, keyboard and touch controls, local cartridges and Prince of Persia checkpoints
- Step, run, pause, reset simulation
- Clocked stepping (forced clock edge) or unclocked ticking
- Tunable run pacing: `Cycles/Frame` and `UI Every` (cycles) to batch simulation and reduce UI/VCD overhead
- Live VCD from Rust simulators and sampled board pins on Arcilator and Verilator
- Watch list + current value table
- Value breakpoints (`signal == value`)
- Export full VCD file for GTKWave
- Redux-backed UX state store for tooling/automation
- LitElement UI components with co-located styles
- Panel components split into modules under `web/app/components/` and bundled by Bun
- Built-in terminal command dispatcher for runner/backend switching, stepping, watches, breakpoints, and memory helpers
- Tabbed workspace:
  - `1. I/O`: Apple II screen and `HIRES`, `COLOR` and `SOUND` toggles, Game Boy LCD and joypad, RISC-V UART and runner debug registers
  - `2. VCD + Signals`: waveform canvas, watch table, event log
  - `3. Memory`: RAM browser + direct byte writes + memory dump loading
  - `4. Schematic`: interactive circuit hierarchy
  - `5. Components`: source-backed component details (`RHDL` + `Verilog`) when source bundles are present
  - `6. Editor`: source editor
- Memory dump utilities:
  - `Save Dump` exports current Apple II RAM to `.bin` and stores it as "last saved"
  - `Download Snapshot` exports current Apple II RAM as a portable `.rhdlsnap` file (includes `startPc` when available)
  - `Load Dump` accepts both raw binary dumps and `.rhdlsnap` snapshot files
  - `Load Last Saved` restores the most recently saved dump from browser storage
  - `Reset (Vector)` resets the Apple II runner from the Memory tab, with optional manual reset-vector override (`$B82A` / `0xB82A`)

## Build pipeline

The [web project](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/README.md) owns the simulator
and workers. It consumes the [visualizer](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-visualizer/README.md)
through a local npm dependency. The [desktop project](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-desktop/README.md)
packages the verified web output. In the [workspace](circt.md#set-up-the-workspace),
`web/` and `web/desktop/` link to `packages/circt-web` and
`packages/circt-desktop`. Run the commands below from the workspace root.

To export the UI for type checks and unit tests, archive the three
packages together with the `web` link. Generating board assets and
verifying the complete production bundle require the workspace and
its hardware designs.

```bash
git archive HEAD web packages/circt-{web,desktop,visualizer} > ui.tar
```

On Windows, enable Developer Mode or grant symlink privileges. In Git
Bash, use these checkout commands before running `bundle install`.

```bash
git clone -c core.symlinks=true --branch codex/circt-reorg https://github.com/skryl/rhdl.git
cd rhdl
```

With `core.symlinks=false`, Git checks out the links as plain files.
If you only need the UI type checks, builds and unit tests, run the Bun
commands in `packages/circt-web` and `packages/circt-desktop` directly.
Keep `packages/circt-visualizer` beside them. The workspace Rake commands
and board tools rely on working links. A checkout on the Linux filesystem
inside WSL also supports them.

The web project ships twelve simulator binaries under `web/assets/pkg`.
To use them locally, install [CIRCT](circt.md#install-the-compiler), then run
the following from the workspace root.

```bash
(cd web && bun install --frozen-lockfile)
bundle exec rake web:check
```

`web:verify` compiles all five designs and compares the inputs and binaries
to `web/assets/pkg/.web_build_stamp`. It loads the interpreter and the matching
ahead-of-time compiler for each design through the web runtime. It also
exercises the Apple II, Game Boy and RISC-V Verilator and Arcilator backends.
For Game Boy it checks boot, joypad input, LCD output, memory, reset and
[checkpoint continuation](#game-boy-checkpoints). The
verification task fails on missing or stale binaries. `web:generate` writes
the runner inputs, source bundles, memory assets and schematics.
`web:bundle:prod` packages them into `web/dist`. The `web:check` task runs
all three steps, then checks each packaged simulator against the recorded
SHA-256 digest and compares the packaged Game Boy ROMs and checkpoints
with the source assets. The integration tests and the optional
[Pages workflow](#deploy-to-github-pages) use the same task.

### Refreshing binaries

To rebuild, install Rust with `wasm32-unknown-unknown`, the pinned CIRCT tools,
Verilator, the LLVM tools and Emscripten. Activate Emscripten in the shell.
Use Verilator 5.032 for the Game Boy build. Its `--json-only --flatten`
tree and generated C++ fields drive the optimized clock schedule. Checking
or using the shipped binaries does not require Verilator's JSON exporter.

```bash
bundle exec rake web:build
```

If the Game Boy design or its saved state format changed, [refresh the
checkpoints](#game-boy-checkpoints) before verifying the new binaries.

```bash
bundle exec rake web:check
git add -- packages/circt-web/assets/pkg/.web_build_stamp
git add -- packages/circt-web/assets/pkg/{ir_*,apple2_*,gameboy_*,riscv_*}.wasm
git add -- packages/circt-web/app/components/runner/config/generated_presets.{mjs,ts}
```

Commit the stamp, binaries and generated presets with the input changes.
CI checks source hashes, regenerated execution plans, the three auxiliary
HDL hierarchies and each binary. The stamp covers the native
CIRCT host and its headers because they transform Arcilator inputs after
hierarchy export. CI also checks that regenerating both preset lists
leaves their tracked contents unchanged. Each preset's JSON descriptor identifies
its model, port directory and compatible binaries. The worker validates
the plan ID, ABI, length and hashes before creating the simulator. The
Pages workflow also checks the packaged file hashes.

The checked-in builds used Rust 1.101.0, CIRCT `firtool-1.143.0-30-gb8898a3b4`,
Verilator 5.032, Clang 24.0.0git and Emscripten 7.0.5 on Linux. Toolchain
upgrades can change binary hashes. To check repeatability with the same
tools, save a copy of `.web_build_stamp`, run `web:build` a second time
and compare the stamps. The builders remap local source paths and use
fresh model directories. The verification task also checks for local paths
in diagnostics embedded in the shipped binaries.

For the optional Ruby terminal, run `bundle exec rake web:mruby` before
bundling. This builds mruby, mirb and the worker locally. The terminal
embeds the Ruby sources under `packages/circt-rb/gems/*/lib` at their
installed require paths. Both `require 'circt'` and `require 'rhdl'` load
the dependency-free interpreter. Rebuild after editing a gem. The terminal
test clocks a Ruby register through reset and checks the sampled outputs
in Chromium.

## Run Web UI

Build and serve the development bundle with live reload.

```bash
bundle exec rake web:start
```

The server adds the reload script to index responses. Files in `web/dist`
can still be served separately without polling the development server.
Use `WEB_WATCH=0` to disable watching or `SKIP_WEB_BUNDLE=1` to serve an
existing production build unchanged. Both modes use the cross-origin
isolation headers required for `SharedArrayBuffer`.

- `Cross-Origin-Opener-Policy: same-origin`
- `Cross-Origin-Embedder-Policy: require-corp`
- `Cross-Origin-Resource-Policy: same-origin`

A custom host needs equivalent headers to run the mirb terminal.
To try just the simulation workers, serve the built files as static
assets and open [http://localhost:8080](http://localhost:8080).

```bash
cd web/dist
python3 -m http.server 8080
```

## Simulation workers

The browser runs the hardware clock in a dedicated Web Worker for each
active simulation. The page handles keyboard and touch events, the
debugger controls and presentation. Look for **worker** next to the
backend name. Large steps and simulation batches leave the page free
to process input. A device that simulates slowly can still respond to
a click.

| Runner | Default | Other available backends |
| --- | --- | --- |
| Generic IR | Interpreter | None |
| 8-bit CPU and MOS 6502 | Compiler | Interpreter |
| Apple II | Compiler | Interpreter, Arcilator, Verilator |
| RISC-V xv6 and Linux | Compiler | Interpreter, Arcilator, Verilator |
| Game Boy | Verilator | Interpreter, Compiler, Arcilator |

A compiled board includes a particular hardware design. The selector
disables incompatible choices. Use **Generic IR** for a saved `.rhdp`
plan or a legacy JSON design. An explicit backend choice carries over to another
runner when the selected runner supports it.

### Run, Pause and Step

Generic IR, CPU, MOS 6502, Apple II and both RISC-V presets keep the live
machine in the worker until the runner is replaced. It loads the ROMs
and guest assets, clocks the circuit, checks breakpoints and executes
memory operations in order. **Run** sends one batch at a time, with a
size limit that adapts to measured execution time. **Pause** stops new
batches. The last one can still finish. A breakpoint stops on the first
matching edge. **Step** executes the requested count in fragments so
**Reset** or a runner switch can interrupt a long step.

The page reads signals at the last completed batch boundary. **I/O**
requests the visible text or graphics page when it needs to draw.
Switching to **Components** or another tab stops these reads. Reopening
**I/O** refreshes the screen even when paused. The worker sends changed
UART output independently so the serial terminal keeps working.

Opening **Memory** reads a window of at most 64 KiB and uses it for both
the hex view and disassembly. Saving a dump requests the configured
guest memory range separately. Closing the tab stops live reads.

Game Boy has a full state-transfer interface. It uses a separate
[playback and debugger protocol](#game-boy-runner) to keep its LCD and
debugger on the same accepted hardware state.

### Troubleshooting worker startup

Serve the production bundle and its matching `assets/pkg/` directory
together. Check that the browser can load `simulation_worker.js` and
`gameboy_worker.js` as scripts from the same origin. A Content Security
Policy must allow these workers. They use private WebAssembly memory
and require no cross-origin isolation. The optional mirb terminal has
separate requirements.

If a worker cannot start, the simulator reports **main thread fallback**
and logs the cause. Performance and responsiveness may suffer. If a
worker that owns the only copy of a running machine fails, the UI stops
and asks you to reload the runner. Game Boy can continue on the page
from the last published checkpoint.

## Game Boy runner

After [building the site](#build-pipeline), run `bundle exec rake web:start`
and open [the local Game Boy runner](http://127.0.0.1:8080/?runner=gameboy).
You can also select **Game Boy System Runner** under **Runners** and click
**Load**. The [preset](https://github.com/skryl/rhdl/blob/codex/circt-reorg/examples/gameboy/config.json) loads the 256-byte
DMG firmware and Prince of Persia (`pop.gb`), opens **1. I/O** and runs
from the **New game menu** when a matching checkpoint is available.

Hold **Right** to enter the game or choose **Level 1** under **Start from**.
Use the arrow keys, **Z** or **A** for A, **X** or **S** for B, **Enter**
for Start and **Shift** or **Backspace** for Select. The on-screen buttons
support the mouse and simultaneous touches. See [joypad input](gameboy.md#joypad-input)
for key combinations and the active-low input bits. In the web terminal,
`key right`, `key start` and `key a` send individual button presses.

All backends run the [handwritten RHDL board](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rb-examples/gems/circt-gameboy/lib/circt/examples/gameboy/hdl/gameboy.rb)
in DMG mode. The [builder](https://github.com/skryl/rhdl/blob/codex/circt-reorg/lib/rhdl/cli/tasks/utilities/web_gameboy_build.rb)
exports one fresh RHDL MLIR hierarchy for Verilator and Arcilator. The Rust
backends consume the flattened design. Each drives the same cartridge bus
and renders the circuit's 160 × 144 four-shade LCD. The browser panel has
no Game Boy audio output.

| Backend | WebAssembly module | Prince of Persia start |
| --- | --- | --- |
| Verilator (Game Boy default) | `gameboy_verilator.wasm` | New game menu |
| Compiler (AOT), Rust | `ir_compiler_gameboy.wasm` | New game menu |
| Arcilator (CIRCT) | `gameboy_arcilator.wasm` | New game menu |
| Interpreter, Rust | `ir_interpreter.wasm` | DMG boot |

**Scheduled Verilator** is enabled by default. The
[clock generator](https://github.com/skryl/rhdl/blob/codex/circt-reorg/lib/rhdl/cli/tasks/utilities/gameboy_schedule/scheduler.rb)
uses the same Verilator input, registers and memories as the ordinary
model. At each dot it selects a path through the hardware expressions
using the current clock enables and CPU decoder. It evaluates the full
transition for events such as I/O writes and DMA, then settles the ordinary
model for debugger access at every batch boundary. The Ruby generator
rejects unrecognized clock and memory layouts during the build.
Uncheck **Scheduled Verilator** to use Verilator's ordinary `eval()` on
every edge. The switch preserves the exact current board state. Single-dot
steps and reset use ordinary evaluation in both modes.

All four backends run the circuit in a dedicated worker. The page handles
input, the debugger controls and the LCD. Each playback batch transfers the
current hardware state and the LCD in order. At each animation callback
the page can present one new hardware frame. It follows the DMG clock at
4,194,304 dots/s, or about 59.73 Hz for 70,224 dots per frame. The simulation
slows down on machines that cannot keep up. A higher display refresh rate
does not speed up the guest.

The scheduled clock starts with one spare packet ready. The worker can
run at most three frame periods ahead, about 50 ms at full speed. New
button levels reach the next request after that queue. Tap timing counts only clocks when the
guest received the requested input. Hiding the tab suspends execution.
Pausing discards unpublished work and leaves the most recent complete
batch immediately available to the debugger. Edits, cartridge changes,
resets and backend switches invalidate queued work. If the browser blocks
worker creation, the page continues from the published state on the main
thread. Turning on tracing keeps the worker clock running.

The [debugger](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/gameboy/lib/debugger.ts) starts a
worker from the last accepted state. A step can span VBlank. During a
breakpoint run, the worker checks the pins after every dot and returns
at the first match. Reset uses a cold-start state captured by the worker
for the current cartridge or restores the selected saved checkpoint.
The page keeps a local copy of the board so the display, memory inspector
and watches can read the same completed state.

Changing **Backend** reloads the preset with its bundled cartridge.
**Pause** and **Resume** retain the current simulation. **Restart**
restores the selected starting point and runs. The global **Reset**
restores it and pauses. One **Step** tick advances one DMG dot. Set
the step count to `70224` for one ordinary LCD frame. Inspect `debug_pc`
and `joystick` in Runner Debug. [Capture a VCD](#panel-visibility-and-tracing)
to inspect the active-low joypad levels sampled by the circuit.

**Open .gb** loads a local cartridge from DMG boot. Supply a complete
ROM-only or MBC1 image (header types `0x00`–`0x03`) up to 2 MiB. The
file must contain all banks declared by the header. Color-only games,
other mappers and persistent cartridge saves are unsupported. Choose
**Prince of Persia** to restore the bundled cartridge.

**3. Memory** can follow the PC, inspect the selected cartridge banks
and read or write VRAM, work RAM and high RAM. Other addresses outside
the debugger map read as `0xFF`. The Apple II dump, snapshot and reset
vector controls are disabled for Game Boy.

### Maintaining the Game Boy worker

The [simulation worker transport](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/runtime/simulation_worker.ts)
pairs a loaded WebAssembly instance with its compiled module. The
[worker host](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/workers/simulation_host.ts)
instantiates a private copy, then handles typed commands in order.
It needs neither shared WebAssembly memory nor cross-origin isolation.
The [Game Boy adapter](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/gameboy/lib/clock.ts) owns
the hardware batches, input levels and pace. Only the adapter publishes
a returned sample to the foreground model. Destroying the transport
terminates pending calls and rejects late results. Reinitialize from
the foreground state before resuming after a debugger edit.

The [Rust state format](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-runtime/ir/common/gameboy_core_checkpoint.rs)
stores the signal words, memory cells, previous clock levels, bus and LCD
for a single engine. The compiler and interpreter use different format
identifiers and memory layouts. The interpreter can pause and resume the
live board but starts a new session from firmware. It has no bundled
Prince of Persia checkpoint.

### Game Boy checkpoints

**Start from** offers **Title**, **New game menu**, **Level 1** and
**DMG boot**. The first three restore actual hardware state captured
during a cold replay. The loader checks the bundle checksum, the design
and ROM hashes, the PC, frame, scanline, input levels and LCD digest.
If the file is unavailable or rejected, the event log records the reason
and the board boots from reset. Custom cartridges always use DMG boot.

Each compiled backend has a separate state format. To regenerate the
tracked bundles after `web:build`, run the [checkpoint generator](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/tools/generate_gameboy_checkpoints.ts)
from the workspace root with the web dependencies installed.

```bash
bun web/tools/generate_gameboy_checkpoints.ts verilator
bun web/tools/generate_gameboy_checkpoints.ts compiler
bun web/tools/generate_gameboy_checkpoints.ts arcilator
git add -u -- packages/circt-web/assets/fixtures/gameboy/roms/
```

The generator follows the [gameplay test](gameboy.md#prince-of-persia-gameplay)
through Level 1, restores each scene into a second simulator and compares
the resulting hardware state after 1,024 more dots. It writes
`pop.verilator.checkpoints`, `pop.checkpoints` and `pop.arcilator.checkpoints`
respectively. Run `bundle exec rake web:check` to verify the bundles
and package them with the ROMs.

## Desktop app (Electrobun)

The [desktop prebuild](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-desktop/scripts/prebuild.ts)
runs `bun run verify:bundle --desktop` in the web project and copies a
verified `web/dist/` to `web/desktop/src/simulator`. Set `CIRCT_WEB_ROOT`
to use another checkout of the web project. The
[web verifier](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/tools/verify_bundle.ts) checks
the terminal, both simulation
workers and the schematic layout and drawing workers. It verifies each
simulator binary and execution plan against the checked-in build stamp
and every generated preset against its model ID. This includes the
separate RISC-V Linux descriptor. The Game Boy check also validates
the firmware, cartridge and backend-specific checkpoint files. The hook
compares each preset’s startup files with the generated assets. Optional
RISC-V software may be absent from both directories. If any check fails,
the hook runs `bun run build:prod` once and checks the result again.
Run `bundle exec rake web:check` to diagnose a binary mismatch. The
desktop package includes the Ruby terminal.

```bash
# From workspace root
bundle exec rake desktop:install   # Install Electrobun dependencies
(cd web/desktop && bun run typecheck && bun run test)
(cd web && bun install --frozen-lockfile)
bundle exec rake web:mruby web:check  # Build the Ruby terminal and production website
(cd web && bun run verify:bundle --desktop)
bundle exec rake desktop:dev      # Build and launch desktop app in dev mode
bundle exec rake desktop:build    # Build dev package output
bundle exec rake desktop:release  # Build stable package output
bundle exec rake desktop:clean    # Remove packaged desktop artifacts
```

`desktop:dev`/`desktop:build`/`desktop:release` rely on the prebuild hook to sync the `web/dist` bundle.

## Runner Presets and Defaults

The [runner table](#simulation-workers) lists the available backends.
Apple II opens by default. Selecting Game Boy starts Prince of Persia on
Verilator. The generic runner is defined in `presets.ts`. The other
presets are generated in `web/app/components/runner/config/generated_presets.ts`.

All presets start with tracing disabled. To enable it on load, set
`runner.traceEnabledOnLoad` to `true` in the runner config and run
`bundle exec rake web:generate`. Legacy configs can use
`runner.defaults.traceEnabled`.

Preset generation source list is controlled by:

- `lib/rhdl/cli/tasks/web_generate_task.rb` (`RUNNER_CONFIG_PATHS`)

Current generated list includes:

- `examples/8bit/config.json`
- `examples/mos6502/config.json`
- `examples/apple2/config.json`
- `examples/gameboy/config.json`
- `examples/riscv/config.json`
- `examples/riscv/config_linux.json`

RISC-V web preset status:

- Included by default in `RUNNER_CONFIG_PATHS` and exported as:
  - `riscv` (xv6)
  - `riscv_linux` (Linux)
- `riscv` maps to UART I/O (`mode: uart`) with:
  - `./assets/fixtures/riscv/software/bin/xv6_kernel.bin`
  - `./assets/fixtures/riscv/software/bin/xv6_fs.img`
  - `./assets/pkg/ir_compiler_riscv.wasm`
  - custom xv6 kernel/disk binaries can be swapped in through runner controls, but the defaults above are the shipped preloads
- `riscv_linux` maps to UART I/O (`mode: uart`) and loads Linux assets when present:
  - `./assets/fixtures/riscv/software/bin/linux_kernel.bin`
  - `./assets/fixtures/riscv/software/bin/linux_initramfs.cpio`
  - `./assets/fixtures/riscv/software/bin/linux_virt.dtb`
  - `./assets/fixtures/riscv/software/bin/linux_bootstrap.bin`
- Note: regenerate assets from `examples/riscv/config.json` / `examples/riscv/config_linux.json` whenever preset defaults change so generated presets stay aligned.
- If RISC-V preset assets are not generated, preset selection still appears but default boot will skip/fail the required loads.

## Deploy To GitHub Pages

The public demo linked above runs from the stable RHDL deployment.
To publish your own copy, choose **GitHub Actions** as the source under
**Settings → Pages** in your fork. Run the
[Pages workflow](https://github.com/skryl/rhdl/blob/codex/circt-reorg/.github/workflows/pages.yml)
from the Actions tab. The `deploy` job reports the URL on success.

The workflow runs `bundle exec rake web:check` with the pinned CIRCT tools,
verifies the bundle and publishes the contents of `web/dist/`, including
`index.html`, `coi-serviceworker.js`, the bundled JavaScript and verified
simulators. GitHub Pages does not let the repository configure COOP/COEP
response headers directly. As a fallback, `index.html` registers
`coi-serviceworker.js` to inject COOP/COEP/CORP on same-origin responses.

## Run Tests

Start with a focused file in `web/`, such as
`bun test test/core/runtime/test_levels.test.ts`. The short level runs
all unit tests without a production build. `bun run test` remains an alias
for the same tests.

```bash
(cd web && bun install --frozen-lockfile && bun run typecheck && bun run test:short)
```

The med level adds Chromium tests for the workers, display, inputs,
panels and other ordinary flows. It omits both long xv6 shell boots.
It includes editor execution and the Ruby terminal when the mruby
assets are present.

```bash
bundle exec rake web:check
(cd web && bunx playwright install chromium && bun run test:med)
```

The full level runs all unit and browser tests including both xv6
shells. Install Emscripten and activate it in the
current shell. Build the optional Ruby terminal before packaging the
site. The full suite serves only files under `web/dist` with the isolation
headers needed by the terminal worker. A missing entry point, model or
worker fails the test even if the original source file is available.

```bash
bundle exec rake web:mruby web:check
(cd web && bunx playwright install chromium && bun run test:full)
```

On Linux with Chromium 145, the [medium run without mruby](https://github.com/skryl/rhdl/actions/runs/52219768797/job/161482695409)
passed 561 tests in 65 seconds. The [full run](https://github.com/skryl/rhdl/actions/runs/52240996414/job/161557801160)
passed 565 in 11 minutes 28 seconds. These times exclude installation
and bundling. The two xv6 boots account for most of the full run.

Both med and full require Chromium and a production bundle. Full also
checks for mruby and xv6 before running. The older `bun run test:integration`
command runs only browser scenarios and permits missing dependencies to
skip those cases. Set `RHDL_REQUIRE_CHROMIUM=1` to require Chromium for
an individual browser test. Add `RHDL_TEST_DIST_ONLY=1` to test the exact
production files, as CI does for its Chromium tests.

Useful integration suites:

- `web/test/integration/simulation_worker.test.ts`
- `web/test/integration/app_load.test.ts`
- `web/test/integration/app_flows.test.ts`
- `web/test/integration/mos6502_compiler_backend.test.ts`
- `web/test/integration/cpu8bit_default_bin_autoload.test.ts`
- `web/test/integration/cpu8bit_programs.test.ts`
- `web/test/integration/gameboy_runner.test.ts`
- `web/test/integration/memory_dump_asset_tree.test.ts`
- `web/test/integration/memory_follow_pc_highlight.test.ts`

Run only state store tests:

```bash
bun test web/test/core/state/store.test.ts
```

### Game Boy tests and benchmark

Run the [Game Boy unit tests](https://github.com/skryl/rhdl/tree/codex/circt-reorg/packages/circt-web/test/components/gameboy) and the
[browser scenarios](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/test/integration/gameboy_runner.test.ts) from
the workspace root. Install the web dependencies before the Playwright
Chromium headless shell. The browser tests use the production bundle.

```bash
(cd web && bun install --frozen-lockfile && bun test test/components/gameboy/)
(cd web && bunx playwright install chromium --only-shell)
bundle exec rake web:check
(cd web && bun test test/integration/gameboy_runner.test.ts)
```

The browser scenarios cover direct links and preset selection, the three
checkpoint backends, LCD pixels, button inputs, stepping, reset, cartridge
replacement and switching runners. The [simulator checks](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/tools/verify_simulators.ts)
also verify that the game reads Start, Right and Down and that the
resulting LCD images match the expected scenes.

With the same dependencies and Chromium installed, run the
[Game Boy benchmark](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/bench/gameboy_wasm_bench.ts).

```bash
bundle exec rake 'bench:web[gameboy]'
```

The task generates and bundles the site, starts Chromium and compares
Verilator, Arcilator and the Rust compiler on Level 1. It reports
simulator and live UI frame rates separately and checks the PC, frame
number and LCD digest at matching points. The optional second argument
sets the sample count, for example `'bench:web[gameboy,5]'`. The
[performance guide](performance.md#game-boy-in-chromium) explains how
the benchmark measures each rate.

To measure frames presented during a real control sequence, first build
the production bundle with `bundle exec rake web:check`. Then run this
from the workspace root.

```bash
(cd web && bun run bench:gameboy:live 180 24 30)
```

The arguments select measured frames, warmup frames and the minimum
acceptable FPS. Use zero for the minimum when reporting slower hosts.
The [live benchmark](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/bench/gameboy_live_bench.ts) checks each
submitted LCD image, the PC, the frame counter and the game's joypad
byte against direct replay, ordinary Verilator and Arcilator. The
independent replays take longer than the timed UI run.

The live benchmark checks that signal tracing starts and ends off and
records no changes. `RHDL_GAMEBOY_IDLE_TRACE=1` logs missed display
opportunities after playback. It leaves signal tracing off.

### Measuring tracing and other views

After the same production build, run the
[tab benchmark](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/bench/gameboy_tabs_bench.ts) in Chromium.

```bash
(cd web && bun run bench:gameboy:tabs)
(cd web && bun run bench:gameboy:tabs 180 24 01101001 componentTab componentGraphTab)
```

The default visits I/O, Components, Signals, Schematic, Memory and Editor.
Each trial restores Level 1 on the Verilator worker, warms up for 24
hardware frames and measures the next 180. The arguments set the measured
frames, warmup, tracing order and optional tab IDs. Use `01` for one pair,
`0110` for the default off/on/on/off order, or `01101001` for eight runs.

Compare `mainThreadMsPerFrame` for renderer CPU cost. Chromium reports
the time spent on the page's main thread, excluding the GPU, compositor
and workers. `workerClockMsPerFrame` measures elapsed time inside worker
clock calls. The two can overlap. `fps` counts hardware frames, including
when the LCD is hidden. Each trial checks the same clock count, program
counter, sampled trace changes and active worker. Only I/O may read or
paint the LCD. Run on an otherwise idle machine to compare timing.

## Notes

- The selected dropdown sample is loaded automatically on startup (default: `assets/fixtures/apple2/ir/apple2.json`).
- Backend selection is in the left control panel.
- The Apple II preset selects `compiler` (AOT WASM). The Game Boy preset selects `verilator`.
- `compiler` in the web UI is `ir_compiler` AOT (precompiled wasm), not runtime `rustc` compilation in-browser.
- Terminal command help is available in-app via `help` and includes runner/backend/theme/sim/watch/breakpoint/memory actions.
- Apple II / CPU runner assets are included under `assets/fixtures/`:
  - `assets/fixtures/apple2/ir/apple2.json` (metadata for the Apple II runner)
  - `assets/fixtures/apple2/ir/apple2.rhdp` (binary plan for the worker)
  - `assets/fixtures/apple2/ir/apple2_sources.json` (`RHDL` + `Verilog` sources for Apple II components)
  - `assets/fixtures/apple2/ir/apple2_schematic.json` (precomputed schematic connectivity for Apple II)
  - `assets/fixtures/cpu/ir/cpu_sources.json` (`RHDL` + `Verilog` sources for CPU components)
  - `assets/fixtures/cpu/ir/cpu_schematic.json` (precomputed schematic connectivity for CPU)
- `assets/fixtures/apple2/memory/appleiigo.rom` (12KB system ROM)
- `assets/fixtures/apple2/memory/karateka_mem.bin` + `assets/fixtures/apple2/memory/karateka_mem_meta.txt` for quick dump load
- Build/update wasm backends only:
  - `bundle exec rake web:build web:verify`
  - `bundle exec rake web:bundle`
- Regenerate web artifacts (IR + source + schematic):
  - `bundle exec rake web:generate`
- Memory tab supports:
  - arbitrary dump file load at offset (via Apple II RAM interface)
  - one-click Karateka dump load (patches reset vector and resets to dump PC)
- Clock options are labeled by execution mode:
  - `forced`: direct process clock stepping (`tick_forced`)
  - `driven`: toggle external clock (for example top-level `clk`) and propagate through combinational logic
- When tracing is enabled, the UI consumes incremental VCD chunks from `trace_take_live_vcd()` on debugger updates.
- Redux state bridge (if `redux.min.js` loads):
  - store: `window.__RHDL_REDUX_STORE__`
  - current in-memory app state: `window.__RHDL_UX_STATE__`
  - manual sync helper: `window.__RHDL_REDUX_SYNC__('manual')`

## Web App Architecture

This section describes the current architecture of the RHDL web simulator and where responsibilities live.

### Runtime model

`web/app/main.ts` starts the application. The composition root in
`web/app/core/bootstrap.ts` connects the DOM, the runtime, Redux state,
controllers and event bindings. UI features live under
`web/app/components/`.

```mermaid
flowchart LR
    Page["Page · input and controls"] -->|ordered commands| Resident["Simulation worker"]
    Module["Compiled WASM module"] --> Resident
    Module --> GB["Game Boy worker"]
    Resident -->|signals, trace, screens, memory| Page
    Page -->|controls and accepted state| GB
    GB -->|hardware checkpoint and LCD| Page
    Page -->|visible panel only| Render["Display, debugger and waveforms"]
    Page -->|nodes, pins and nets| Layout["ELK layout worker"]
    Layout -->|positions and wire routes| Page
    Page -->|geometry and wire activity| Graph["Schematic drawing worker"]
    Graph --> Canvas["Schematic canvas"]
```

The [shared transport](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/runtime/simulation_worker.ts)
passes a compiled `WebAssembly.Module` to a worker, which creates a
private instance with the [worker host](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/workers/simulation_host.ts).
The [resident worker](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/workers/machine.ts)
owns the circuit, loaded media, mutable memory and tracing state.
[Ordered requests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/runtime/worker_channel.ts)
link each operation to a reply from the same session. A switch destroys
the previous channel. The [page-side client](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/runtime/worker_simulator.ts)
exposes the latest accepted values for synchronous inspection.

### Adding a runner or backend

- Define the preset and regenerate its configuration and fixtures. Supply
  the exact binary path for each supported compiled backend.
- Use the simulator ABI in
  [WasmIrSimulator](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/runtime/wasm_ir_simulator.ts).
  Implement runner operations for any board-specific memory and I/O.
  Keep DOM, audio and rendering on the page. Send plain data and
  transferable buffers through the
  [machine protocol](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/sim/runtime/machine_protocol.ts).
- Add the binary to the build and verification tasks. Verify the design
  and backend identity in the browser, then exercise reset, stepping,
  breakpoints and the runner's I/O. Add a dedicated worker transport
  only when the board needs a different execution model.

### Controllers and views

[The controller registry](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/core/controllers/registry.ts) groups
the shell, runner, component explorer, board I/O, simulation and watch
controls. [Lazy getters](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/core/controllers/registry_lazy_getters.ts)
create their controllers when first needed.
[Startup](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/core/controllers/startup.ts) initializes a preset,
then connects its bindings. This order also applies to direct links
that start a running board before the first click.

The shell in `web/index.html` hosts the panels. Lit components in
`web/app/components/*/ui/` render individual views and own their
styles. Bindings forward DOM events to the controllers. The Redux
bridge exposes snapshots for development and browser tests.

### Panel visibility and tracing

Trace capture starts disabled. Turning it on records signal changes even
when you leave **VCD + Signals**. Reopening the tab shows the latest
samples. The visible waveform redraws on new data, an explicit clear,
a resize or a theme change. Pausing with an unchanged trace stops those
draws. Opening **I/O** refreshes its display and debug values.

**Components** updates live signal values independently of trace capture.
The resident worker returns the current signal values in one array per
batch. With tracing off, it still supplies those values to the debugger.
Only an enabled trace records the changes over time.
**Schematic** colors active wires when tracing is enabled. Zooming or
changing a signal leaves the legend in place. A resize or theme change
repaints it. When Game Boy supplies several batches in one display
refresh, the panels show the latest state and the trace retains every
requested sample.

Select **Start** under **Trace**, run the board, then choose **Stop** and
**Save VCD**. Rust simulators supply a native trace. Arcilator and Verilator
expose a fixed set of board pins. Their **pins sampled per batch** mode
captures the initial values and changes at each published batch boundary.
On Game Boy the trace uses the input level that the worker actually clocked.
Discarded work cannot add samples.

Each timestamp in a sampled pin VCD counts a sample. The 1 ns timescale
lets viewers display the samples in order. It does not represent elapsed
board time. Set a smaller batch or use single steps to inspect a pulse
that might start and end between samples. **Clear** discards the current
recording. A stopped trace remains available to download.

In the Editor tab, **Execute in mirb** runs your current Vim buffer.
There is no need to save it first. A failed export reports an error in
the editor terminal. A new execution reads the buffer again. Long programs
and multiline Ruby strings travel to the interpreter as UTF-8 source.
This feature requires the optional [mruby build](#refreshing-binaries).

The editor and terminal drawer keep separate command sessions. Closing
either view releases its Ghostty canvas and animation loop. Reopening it
recreates the surface from the current output and prompt. Text selection
in the old canvas is transient.

The [Chromium visibility test](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/test/integration/renderer_visibility.test.ts)
visits every tab, counts canvas draws, schematic worker requests and table
renders, and checks that switching back restores live updates.

### Schematic Renderer

The component schematic tab (`4. Schematic`) renders interactive RTL schematics
with hierarchical drill-down into sub-components.

**Layout** loads [ELK.js](https://github.com/kieler/elkjs) (Eclipse Layout
Kernel) when the first diagram opens. A worker computes symbol and pin
positions and routes the wires. Selecting another diagram cancels a pending
layout. Zooming, panning and tracing reuse the existing geometry. When worker
startup is blocked, the page loads the same layout engine locally.

**Rendering** uses [@circt/visualizer](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-visualizer/src/index.ts)
in both the page and the [drawing worker](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/app/components/explorer/workers/schematic_render_worker.ts).
When OffscreenCanvas is available, the page transfers drawing to the
worker. The worker keeps the geometry until the layout changes.
Live updates send the viewport, palette and one byte of activity flags
per net, pin and wire. WebGL 2 draws all routed wire segments in one instanced pass
and the symbols, nets and pins in another. The Canvas 2D fallback uses
the same `RenderList` and theme palette. If the browser blocks the drawing
worker, the page draws the schematic itself. If the worker loses a canvas
after transfer, the page creates a fresh one when the tab is visible.
This keeps the active simulation in its own worker.
The [WebGL browser test](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/test/integration/schematic_webgl_wires.test.ts)
exercises this recovery, the zoom controls and the legend.

**Interaction** checks pins first, then nets and component symbols.
A click selects a component or highlights a signal. A double-click drills down
into a child component's internal schematic. Left-button drag pans the viewport,
mouse wheel/trackpad scroll zooms around the cursor, and `Zoom +` / `Zoom -` /
`Reset View` buttons provide explicit viewport controls.

**Live activity** updates the signal table while the schematic is open.
With tracing enabled, nonzero signals turn green and changes flash amber.
Disabling tracing clears those colors even while paused. With tracing
disabled, signal samples leave the wiring and connection list unchanged.
Pan, zoom, hierarchy changes and completed layouts still update the drawing.

The legend at the bottom right identifies components in cyan, I/O ports in
purple, operations and assignments in amber, memory in copper, nets in
green and pins in gray.

### Testing strategy

Unit tests under `web/test/components` and `web/test/core` cover the
message protocol, clock scheduling and state transitions. The
[worker browser suite](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-web/test/integration/simulation_worker.test.ts)
instruments the page's WASM exports. It fails if a supported worker
silently falls back, runs a different machine or clocks hardware on the
page. It also blocks replies during pause, reset and runner replacement,
injects a worker failure, and checks a downloaded VCD at a breakpoint.

After building, run the same startup, worker and renderer checks used in CI.
The CPU, MOS 6502 and RISC-V tests require a successful load at the expected
address. A missing program fails the production tests.

```bash
cd web
RHDL_REQUIRE_CHROMIUM=1 RHDL_TEST_DIST_ONLY=1 bun test \
  test/integration/cpu8bit_default_bin_autoload.test.ts \
  test/integration/mos6502_compiler_backend.test.ts \
  test/integration/riscv_runner_load_flow.test.ts \
  test/integration/simulation_worker.test.ts \
  test/integration/gameboy_runner.test.ts \
  test/integration/renderer_visibility.test.ts \
  test/integration/schematic_zoom_pan.test.ts \
  test/integration/schematic_webgl_wires.test.ts
```

The [full browser suite](#run-tests) additionally exercises saved memory,
guest programs, source annotations and xv6 terminal input. Hardware
boot tests can take several minutes.

### Static Assets

- `assets/pkg`: wasm artifacts.
- `assets/fixtures`: generated IR/source/schematic fixtures and sample binary assets.
- `bundle exec rake web:build`: wasm build pipeline entrypoint.
- `bundle exec rake web:bundle`: Bun bundle entrypoint for `web/dist/`.
- `bundle exec rake web:generate`: web asset generation entrypoint (builds wasm first when missing).
