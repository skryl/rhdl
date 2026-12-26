# RHDL IR Web Simulator (p5.js + WASM)

This app runs RHDL IR simulator backends in the browser via WebAssembly and renders live VCD waveforms with p5.js.

Architecture details are included at the bottom of this page.

## Features

- Load RHDL-generated IR JSON
- Select backend (`interpreter`, `jit`, `compiler`)
- Preconfigured runner presets (Generic, CPU, MOS 6502, Apple II, Game Boy)
- One-click Apple II runner setup (IR + ROM load)
- Step, run, pause, reset simulation
- Clocked stepping (forced clock edge) or unclocked ticking
- Tunable run pacing: `Cycles/Frame` and `UI Every` (cycles) to batch simulation and reduce UI/VCD overhead
- Live VCD streaming from Rust tracer to the browser
- Watch list + current value table
- Value breakpoints (`signal == value`)
- Export full VCD file for GTKWave
- Redux-backed UX state store for tooling/automation
- LitElement UI components with co-located styles
- Panel components split into modules under `web/app/components/` and bundled by Bun
- Built-in terminal command dispatcher for runner/backend switching, stepping, watches, breakpoints, and memory helpers
- Tabbed workspace:
  - `1. I/O`: Apple II display + `HIRES`, `COLOR`, `SOUND` toggles, keyboard input queue, debug registers
  - `2. VCD + Signals`: waveform canvas, watch table, event log
  - `3. Memory`: RAM browser + direct byte writes + memory dump loading
  - `4. Components`: source-backed component details (`RHDL` + `Verilog`) when source bundles are present
- Memory dump utilities:
  - `Save Dump` exports current Apple II RAM to `.bin` and stores it as "last saved"
  - `Download Snapshot` exports current Apple II RAM as a portable `.rhdlsnap` file (includes `startPc` when available)
  - `Load Dump` accepts both raw binary dumps and `.rhdlsnap` snapshot files
  - `Load Last Saved` restores the most recently saved dump from browser storage
  - `Reset (Vector)` resets the Apple II runner from the Memory tab, with optional manual reset-vector override (`$B82A` / `0xB82A`)

## Build pipeline

The repository ships ten simulator binaries under `web/assets/pkg`.
To use them locally, install [CIRCT](circt.md), then run the following from
the checkout.

```bash
(cd web && bun install --frozen-lockfile)
bundle exec rake web:check
```

`web:verify` compiles all five designs and compares the inputs and binaries
to `web/assets/pkg/.web_build_stamp`. It loads the interpreter and the matching
ahead-of-time compiler for each design through the web runtime. It also
exercises the Apple II and RISC-V Verilator and Arcilator backends. The
verification task fails on missing or stale binaries. `web:generate` writes
the runner inputs, source bundles, memory assets and schematics.
`web:bundle:prod` packages them into `web/dist`. The `web:check` task runs
all three steps, then checks each packaged simulator against the recorded
SHA-256 digest. Pull requests and GitHub Pages builds use this same task.

### Refreshing binaries

To rebuild, install Rust with `wasm32-unknown-unknown`, the pinned CIRCT tools,
Verilator, the LLVM tools and Emscripten. Activate Emscripten in the shell.

```bash
bundle exec rake web:build web:verify
git add web/assets/pkg/.web_build_stamp web/assets/pkg/{ir_*,apple2_*,riscv_*}.wasm
```

Commit the stamp and binaries with the inputs that changed. CI checks
source hashes, regenerated runtime JSON, both auxiliary HDL hierarchies and
each binary. The Pages workflow also checks the packaged file hashes.

The checked-in builds used Rust 1.100.1, CIRCT `firtool-1.143.0`, Verilator
5.032, Clang and LLD 19.1.7, and Emscripten 7.0.5 on Linux. Toolchain
upgrades can change binary hashes. To check repeatability with the same
tools, save a copy of `.web_build_stamp`, run `web:build` a second time
and compare the stamps. The builders remap local source paths and use
fresh model directories. The verification task also checks for local paths
in diagnostics embedded in the shipped binaries.

For the optional Ruby terminal run `bundle exec rake web:mruby` before
bundling. This builds mruby, mirb and the worker. Only Ruby source files
are embedded. The terminal assets are local build products.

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

If you use a custom server, you must set equivalent headers.

Without those headers, the mirb worker will not be able to use `SharedArrayBuffer`.

Manual example (must be configured to emit COOP/COEP):

```bash
cd web/dist
python3 -m http.server 8080
```

Open [http://localhost:8080](http://localhost:8080).

## Desktop app (Electrobun)

Desktop builds package the same `web/dist/` output into `web/desktop/src/simulator` via
`web/desktop/scripts/prebuild.ts`.

```bash
# From repository root
bundle exec rake desktop:install   # Install Electrobun dependencies
bundle exec rake web:bundle       # Ensure web/dist is fresh (or run `bun run build` in web/)
bundle exec rake desktop:dev      # Build and launch desktop app in dev mode
bundle exec rake desktop:build    # Build dev package output
bundle exec rake desktop:release  # Build stable package output
bundle exec rake desktop:clean    # Remove packaged desktop artifacts
```

`desktop:dev`/`desktop:build`/`desktop:release` rely on the prebuild hook to sync the `web/dist` bundle.

## Runner Presets and Defaults

Runner presets are generated into:

- `web/app/components/runner/config/generated_presets.ts`

Current generated runner order:

- `generic` (manual IR runner, from `presets.ts`)
- `cpu`
- `mos6502`
- `apple2`
- `gameboy`
- `riscv`
- `riscv_linux`

Current defaults:

- Default runner preset: `apple2`
- Default backend state: `compiler` (`Compiler (AOT)`)
- Trace capture starts disabled on load for all presets (`traceEnabledOnLoad: false`)
- To auto-enable trace at runner load, set `runner.traceEnabledOnLoad: true` (or legacy `runner.defaults.traceEnabled: true`) in the runner config JSON before `bundle exec rake web:generate`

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

- A workflow is included at `.github/workflows/pages.yml`.
- It runs `bundle exec rake web:check` with the pinned CIRCT tools.
- It publishes the contents of `web/dist/`, including `index.html`,
  `coi-serviceworker.js`, the bundled JavaScript and verified simulators.
- GitHub Pages does not let this repo configure COOP/COEP response headers directly.
- `index.html` registers `coi-serviceworker.js` to inject COOP/COEP/CORP on same-origin responses as a fallback.
- Enable Pages in repository settings:
  - `Settings -> Pages -> Source: GitHub Actions`
- Deploy URL will be exposed in the workflow run after the `deploy` job completes.

## Run Tests

Run the unit tests from the checkout. They do not require a production build.

```bash
(cd web && bun install --frozen-lockfile && bun run typecheck && bun run test)
```

For all browser scenarios, install Emscripten and activate it in the
current shell. Build the optional Ruby terminal before packaging the
site. The tests serve the production bundle with the isolation headers
needed by the terminal worker.

```bash
bundle exec rake web:mruby web:check
(cd web && bunx playwright install chromium && bun run test:integration)
```

For a simulator-only build, omit `web:mruby`. The two mruby scenarios
are skipped when their assets are absent. A missing browser or xv6
image also produces explicit skips. Check the skip count when verifying
a complete build.

Useful integration suites:

- `web/test/integration/app_load.test.ts`
- `web/test/integration/app_flows.test.ts`
- `web/test/integration/mos6502_compiler_backend.test.ts`
- `web/test/integration/cpu8bit_default_bin_autoload.test.ts`
- `web/test/integration/cpu8bit_programs.test.ts`
- `web/test/integration/memory_dump_asset_tree.test.ts`
- `web/test/integration/memory_follow_pc_highlight.test.ts`

Run only state store tests:

```bash
bun test web/test/state/store.test.ts
```

## Notes

- The selected dropdown sample is loaded automatically on startup (default: `assets/fixtures/apple2/ir/apple2.json`).
- Backend selection is in the left control panel.
- `compiler` (AOT wasm) is the default backend state at startup.
- `compiler` in the web UI is `ir_compiler` AOT (precompiled wasm), not runtime `rustc` compilation in-browser.
- Terminal command help is available in-app via `help` and includes runner/backend/theme/sim/watch/breakpoint/memory actions.
- Apple II / CPU runner assets are included under `assets/fixtures/`:
  - `assets/fixtures/apple2/ir/apple2.json` (from `examples/apple2/hdl/apple2`)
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
- The UI consumes incremental VCD chunks from `trace_take_live_vcd()` each frame.
- Redux state bridge (if `redux.min.js` loads):
  - store: `window.__RHDL_REDUX_STORE__`
  - current in-memory app state: `window.__RHDL_UX_STATE__`
  - manual sync helper: `window.__RHDL_REDUX_SYNC__('manual')`

## Web App Architecture

This section describes the current architecture of the RHDL web simulator and where responsibilities live.

### Runtime Model

- `web/app/core/bootstrap.ts` is the composition root.
- `web/app/main.ts` loads UI components and starts bootstrap.
- Bootstrap creates:
  - DOM refs (`bindings/dom_bindings.ts`)
  - mutable runtime context (`runtime/context.ts`)
  - mutable UX state (`state/initial_state.ts`)
  - Redux store + bridge (`state/store.ts`, `state/store_bridge.ts`)
  - controller registry (`controllers/registry_controller.ts`)
  - startup orchestration (`controllers/startup_controller.ts`)

### Layering

- `state/`: reducers, actions, store plumbing, redux sync helpers.
- `runtime/`: backend definitions, wasm simulator wrapper, VCD parser.
- `controllers/`: app behavior and orchestration. High-level intent lives here.
- `controllers/terminal/`: command routing and command handlers.
- `controllers/registry_lazy/`: lazy construction for heavy controller/managers.
- `managers/`: reusable behavior units (watch manager, dashboard layout manager).
- `bindings/`: DOM event wiring that maps UI events to controller-domain operations.
- `components/`: LitElement panels and rendering helpers.
- `lib/`: shared pure utilities (numeric parsing, IR metadata, dashboard/state helpers).

### Registry + Domains

`createControllerRegistry` returns grouped domains consumed by startup/bindings:

- `shell`
- `runner`
- `components`
- `apple2`
- `sim`
- `watch`

Each domain exposes cohesive capabilities instead of one flat API bag. Lazy getters in
`controllers/registry_lazy/*` defer heavy object construction until needed.

### Startup Contract

`startApp` receives explicit grouped dependencies:

- `env`: host environment hooks
- `store`: state dispatchers/sync helpers
- `util`: pure utility functions
- `keys`: storage keys/constants
- `bindings`: binding constructors + UI binding registry
- `app`: registry domains

This keeps startup deterministic and testable without browser globals.

### UI Composition

- `index.html` contains shell markup and panel containers.
- Lit components (`components/*.ts`) own panel-specific rendering and styles.
- Bindings attach listeners and call domain methods.
- Redux sync snapshots app state for toolability and test instrumentation.

### Schematic Renderer

The component schematic tab (`5. Schematic`) renders interactive RTL schematics
with hierarchical drill-down into sub-components.

**Layout** is handled by [ELK.js](https://github.com/kieler/elkjs) (Eclipse Layout
Kernel), a port-aware hierarchical layout engine loaded from CDN. An adapter
converts the internal render list into an ELK graph, runs the layout, and maps
computed positions back onto the schematic primitives (symbols, pins, nets, wires).

**Rendering** uses a WebGL 2.0 instanced pipeline as the primary backend, with a
Canvas 2D fallback for environments where WebGL is unavailable (e.g. headless
browsers). Both renderers consume the same flat `RenderList` of typed primitives
and resolve colors from a shared theme palette. The WebGL path uses SDF
rounded-rect fragment shaders for crisp edges at any zoom level.

**Interaction** is built on a spatial R-tree index over rendered elements.
Single-click selects a component or highlights a signal; double-click drills down
into a child component's internal schematic. Left-button drag pans the viewport,
mouse wheel/trackpad scroll zooms around the cursor, and `Zoom +` / `Zoom -` /
`Reset View` buttons provide explicit viewport controls.

**Live activity** updates wire and net colors each frame based on current signal
values from the running simulation — non-zero signals highlight in green, toggled
signals flash amber. This animation is gated by trace state: when trace is off,
schematic activity is static; when trace is on, live activity animates.

Each element type has a distinct color: cyan for components, purple for IO ports,
amber for ops/assigns, copper for memory, green for nets, and neutral gray for
pins. A color legend is drawn in screen space in the bottom-right corner.

### Testing Strategy

- Unit tests:
  - controller units (`test/controllers`)
  - binding units (`test/bindings`)
  - manager/runtime/lib/state modules
- Browser integration tests (`test/integration`):
  - app load smoke
  - core user flows (runner load, memory dump actions, run/pause, terminal commands)

### Static Assets

- `assets/pkg`: wasm artifacts.
- `assets/fixtures`: generated IR/source/schematic fixtures and sample binary assets.
- `bundle exec rake web:build`: wasm build pipeline entrypoint.
- `bundle exec rake web:bundle`: Bun bundle entrypoint for `web/dist/`.
- `bundle exec rake web:generate`: web asset generation entrypoint (builds wasm first when missing).
