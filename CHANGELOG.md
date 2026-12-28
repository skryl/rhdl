# Changelog

All notable changes to RHDL will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Breaking changes

- Design compilation now requires CIRCT `firtool-1.143.0`, including native simulator payloads and netlists. Pure Ruby simulation, compatible saved models and legacy runtime JSON can run without the CIRCT toolchain.
- `to_ir` and `to_circt` now return HW/Comb/Seq MLIR. Use `to_circt_nodes` for the typed module, `to_flat_circt_nodes` for a flattened module and `to_firrtl` for FIRRTL. The native simulator is `RHDL::Sim::Native::IR::Simulator`. See the [migration guide](packages/circt-docs/docs/circt.md) before upgrading.
- Verilog import uses `circt-verilog`. Export uses `firtool` by default. A failed batch export now exits with an error.
- The checked-in web simulator binaries are paired with regenerated designs. CI verifies the pairings and runs the binaries before deployment.

These changes target the next major release. The current gem version remains unchanged until release.

### Project layout

- The [workspace](packages/circt-workspace/README.md) groups 15 projects under
  `packages/`. Ruby SDK and board development uses 25 versioned path gems.
  Use `bundle install` from the checkout. The local `rhdl.gemspec` is for
  development. The checkout blocks gem releases and tag pushes from Rake.
- Run the [quick start](README.md#quick-start) with just Ruby. The interpreter
  works with gems disabled. Compiling a new design still requires the pinned
  CIRCT tools.
- Run `bundle exec rake packages:verify` to check project boundaries and
  documentation. The [isolated component workflow](packages/circt-workspace/README.md#test-an-isolated-component)
  exports committed sources and their dependencies without fetching code.
- The [developer guides](packages/circt-docs/README.md) and screenshots now
  live together. Existing local `docs/` paths remain available through a symlink.

### CIRCT API migration

| Earlier call or type | Use now |
| --- | --- |
| `component.to_ir` as a Ruby object | `component.to_circt_nodes` returns the typed top module. `to_ir` and `to_mlir` return MLIR text. |
| Standalone MLIR for a hierarchy | `component.to_mlir_hierarchy` or `component.to_circt_design.mlir` includes the top and its dependencies. |
| `component.collect_submodule_specs` | `component.to_circt_design.modules` and `design.component_names` preserve every parameter specialization. |
| `component.to_flat_ir` | `component.to_flat_circt_nodes` returns the flattened typed module. |
| `component.to_circt` as FIRRTL | `component.to_firrtl` or `to_firrtl_hierarchy`. `to_circt` now returns MLIR. |
| Ruby IR package or hand-encoded simulation hashes | Pass a verified `Design` to `RHDL::Sim::Session.open` with an explicit backend. Save a `Model` directory to run again without CIRCT. |
| Previously exported runtime JSON | Use `input_format: :circt` on the native simulator. `component.to_circt_runtime_json` remains an explicit compatibility export. |
| Direct Rust text reader | Compile MLIR on the host. Load the resulting binary plan with `input_format: :plan`. |
| `RHDL::Codegen::IR::IrSimulator` | `RHDL::Sim::Native::IR::Simulator` with `backend: :interpreter`, `:jit` or `:compiler`. |
| Direct Verilog emission | `component.to_verilog` exports the hierarchy with `firtool`. |

### Added

- A verified `to_circt_design` result can supply MLIR, a binary simulation plan, Verilog and a gate netlist from the same hierarchy. See the [compilation guide](packages/circt-docs/docs/circt.md).
- The [Game Boy web simulator](packages/circt-docs/docs/web_simulator.md#game-boy-runner) runs the handwritten design with a live LCD, keyboard input and touch controls. It starts Prince of Persia on Verilator. Arcilator and the Rust compiler can resume the same scenes. The [Chromium benchmark](packages/circt-docs/docs/performance.md#game-boy-in-chromium) compares simulation and display performance.
- The [extension guide](packages/circt-docs/docs/circt.md#extending-the-toolchain) connects a JavaScript emitter and a standalone lookup-table backend. Saved models can include source locations for diagnostics.
- The [Game Boy replay](packages/circt-docs/docs/gameboy.md#prince-of-persia-gameplay) exercises the staged reference, direct import, freshly raised RHDL and handwritten hardware with scripted inputs.
- The [SPARC64 dual-core check](examples/sparc64/README.md) verifies guest results and communication through shared memory.
- The [AO486 CLI](packages/circt-docs/docs/cli.md#examples-ao486-command) runs the CPU-top import, bounded parity and DOS workflows.
- Added a dedicated xv6 workflow section to `docs/riscv.md` for RISC-V:
  - source tree layout
  - local artifact generation via `examples/riscv/software/build_xv6.sh`
  - xv6 readiness/shell spec commands
  - boot tracer usage
  - current web runner integration status

### Changed

- Arcilator sessions and board runners call the initializer recorded in the state layout. Packed register presets and logical resets keep their separate values.
- Game Boy traces read the T80 program counter, instruction and bus signals through named ports across direct and regenerated models.
- The [Apple II CLI](packages/circt-docs/docs/cli.md#examples-apple-ii-command) now accepts the runner's Ruby, IR and CIRCT mode names. Existing `--mode hdl` commands select Ruby or the requested native IR backend.
- Updated RISC-V docs to include xv6 compatibility coverage and direct commands for `xv6_readiness_spec` and `xv6_shell_io_spec`.
- All [web simulator presets](packages/circt-docs/docs/web_simulator.md#simulation-workers) now run the hardware clock in a worker on supported browsers. The schematic uses separate workers for layout and drawing. Hidden panels stop rendering while requested traces continue to record.
- The [signal viewer](packages/circt-docs/docs/web_simulator.md#panel-visibility-and-tracing) can now export sampled board pins from Arcilator and Verilator alongside the existing Rust tracing support.
- Updated top-level README documentation links/descriptions to include RISC-V + xv6 workflow guidance.
- Clarified `.gitignore` intent for local `examples/riscv/software/bin/` xv6 build outputs.

## [1.0.0] - 2025-01-18

### Added

- Initial stable release as a Ruby gem
- Gate-level HDL simulation with signal propagation
- MOS 6502 CPU implementation (behavioral model)
- HDL export to Verilog
- Interactive terminal GUI (TUI) for debugging
- Diagram generation (SVG, PNG, DOT formats)
- Component library:
  - Logic gates (AND, OR, XOR, NOT, NAND, NOR, XNOR, Buffer, Tristate)
  - Arithmetic (Adder, Subtractor, Multiplier, Divider, ALU, Comparator)
  - Sequential (D/T/JK/SR flip-flops, Register, Counter, ProgramCounter)
  - Combinational (Mux, Demux, Decoder, Encoder, BarrelShifter)
  - Memory (RAM, ROM, RegisterFile, Stack, FIFO)
- Gate-level synthesis for 53 HDL components
- Parallel test execution support
- Apple II terminal emulator demo
