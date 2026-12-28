# CIRCT developer guides

Build a circuit in Ruby, JavaScript or Rust, import hardware descriptions,
or connect another frontend through MLIR. The [RHDL workspace](https://github.com/skryl/rhdl/blob/codex/circt-reorg/README.md#projects)
contains the SDKs, compiler host, simulators, applications and these guides.
The toolchain builds on [LLVM CIRCT](https://circt.llvm.org/).

| Start here | What you can do |
| --- | --- |
| [Quick start](https://github.com/skryl/rhdl/blob/codex/circt-reorg/README.md#quick-start) | Clone the workspace, run a Ruby circuit and install the toolchain |
| [Hardware reference](reference.md) | Work through Ruby examples, board runners, CLI commands and test levels |
| [Architecture](docs/overview.md) and [compiler](docs/circt.md) | Follow the compiler, imported designs and runtime boundaries |
| [DSL](docs/dsl.md) and [components](docs/components.md) | Describe combinational logic, registers, memories and state machines |
| [Simulation](docs/simulation.md) and [debugging](docs/debugging.md) | Drive signals, observe clock edges and inspect waveforms |
| [Export](docs/export.md), [gates](docs/gate_level_backend.md) and [diagrams](docs/diagrams.md) | Generate HDL, simulate synthesized logic and draw schematics |
| [Web and desktop](docs/web_simulator.md) | Build the simulator and test the browser workers |
| [Game Boy](docs/gameboy.md), [RISC-V](docs/riscv.md), [Apple II](docs/apple2.md) and [more boards](reference.md#examples) | Run a system, compare backends and verify imported hardware |
| [CLI](docs/cli.md) and [benchmarks](docs/performance.md) | Run workflows and reproduce measurements |

## Follow a design through the compiler

```mermaid
flowchart TD
  Ruby["Ruby component"] --> Ref["Ruby reference interpreter"]
  Ruby --> Emit["Ruby elaboration"]
  Emit --> MLIR["HW / Comb / Seq MLIR text or bytecode"]
  External["JavaScript, Rust or another emitter"] --> MLIR
  HDL["Verilog, SystemVerilog and staged VHDL"] --> Tools["circt-verilog, GHDL and host passes"]
  Tools --> MLIR
  MLIR --> Check["Pinned CIRCT verification and typed host"]
  Check --> Design["Verified design, selected top and source locations"]
  Design --> Report["Import report"]
  Report --> Raise["Raise to editable Ruby"]
  Raise --> Ruby
  Design --> Synth["CIRCT synthesis and gate lowering"]
  Synth --> Lanes["Gate simulator"]
  Design --> Rust["Typed lowering to RHDP"]
  Rust --> Native["Rust interpreter, JIT or compiler"]
  Design --> Arc["Arcilator and LLVM"]
  Design --> SV["firtool SystemVerilog"]
  SV --> V["Verilator"]
  Design --> Custom["Custom build and open adapter"]
  Native --> Session["Simulation session"]
  Arc --> Session
  V --> Session
  Custom --> Session
  Ref --> Pins["Shared pin vectors"]
  Session --> Pins
  Native --> Wasm["WebAssembly builds"]
  Arc --> Wasm
  V --> Wasm
  Wasm --> Worker["Web simulation worker"]
  Worker --> UI["Display, controls and visualizer"]
  UI --> Desktop["Desktop bundle"]
```

A design carries its verified bytecode, selected top and source information.
Compiling a new one requires the pinned CIRCT release. A saved model can run
with the corresponding runtime and compatible target. The
[artifact contracts](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-contracts/README.md) describe model identity,
debug information and the binary execution plan used by Rust.

## Run a different frontend on the same backends

[The inverter example](examples/frontend.rb) implements an emitter in a few
lines. It emits a four-bit inverter as MLIR and checks all 16 input values.
After [installing the compiler and backends](https://github.com/skryl/rhdl/blob/codex/circt-reorg/README.md#compile-and-simulate),
run these commands from the root of the RHDL checkout.

```sh
bundle exec ruby packages/circt-docs/examples/frontend.rb interpreter
bundle exec ruby packages/circt-docs/examples/frontend.rb arcilator
bundle exec ruby packages/circt-docs/examples/frontend.rb verilator
```

Pass `jit` or `compiler` to select the other Rust engines. An emitter can
return MLIR text, bytecode, a verified design or a
`CIRCT::Compiler::Emission` with files, source hints and provenance. Supply
the intended top when the input has multiple roots. Use MLIR locations for
source spans. The verifier and top-selection checks also apply to external
emitters.

The [JavaScript counter](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-js-examples/counter.mjs) and
[Rust frontend](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rs/README.md) exercise this boundary independently.
For a source-language round trip, use `CIRCT::Import.from_mlir` for inspection
or `CIRCT::Raise.to_components` to recover Ruby components. Recompile the
returned class with `frontend: :ruby` to exercise Ruby elaboration. The
[installed test](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rb/test/compiler_installed.rb) performs the whole
round trip and simulates its new output.

## Add a backend

Start from the [truth table example](https://github.com/skryl/rhdl/blob/codex/circt-reorg/examples/backends/truth_table.rb).
A builder implements `build(design, target:, **options)` and `open(model)`.
A runtime accepting the `signals` capability provides `poke`, `peek`,
`evaluate`, `tick` and `close`. Register only supported targets and
capabilities. A session will reject unsupported features before dispatch.

```ruby
require 'circt/sim/rust'
require_relative 'examples/backends/truth_table'

registry = CIRCT::Backends.new
registry.register(:table, TruthTable::Builder.new, capabilities: [:signals])
design = CIRCT.compile('hw.module @Wire(in %a: i1, out y: i1) { hw.output %a : i1 }',
                       frontend: :mlir)
CIRCT::Session.open(design, backend: :table, registry: registry) do |sim|
  sim.poke(:a, 1).evaluate.expect(:y, 1)
end
```

The example uses the Rust interpreter to enumerate a small circuit once.
Later sessions read the saved table directly. A different adapter may
compile verified MLIR via its own tools. A persisted model must identify
its backend, target, source fingerprint, selected top, lowering tools and
options. Use `CIRCT::Model.build` for the standard cache and validation.

## Decide what to test

Start with one package's tests. Run `bundle exec rake packages:check` after
changing gem boundaries and `bundle exec rake packages:native packages:contracts`
after changing compiler or simulator integration. Shared
[counter vectors](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-conformance/README.md) check the Ruby reference,
Rust engines and JavaScript simulator against the same expected edges.
See [test tiers](reference.md#rake-tasks) for board-level verification.

## Check the guides

From `packages/circt-docs`, run `ruby --disable-gems test/links.rb` to
check local links, screenshots and heading anchors offline. From the
workspace root, `ruby --disable-gems packages/circt-docs/test/links.rb .`
also checks the project READMEs and links into the rest of the checkout.
