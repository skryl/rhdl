# CIRCT Ruby SDK

The SDK provides a Ruby hardware frontend, a typed CIRCT compiler interface,
backend plugins and a reference simulator. All 17 gems in this directory
use the development version `0.1.0.pre.1`. The published `circt` verifier
preview has a smaller API. Use this checkout for the examples below.
The unrelated `rhdl` package on RubyGems is not required.

## Start with the Ruby interpreter

Ruby 3.1 or newer can run the reference interpreter from this package
alone. From the workspace root, use
`RHDL_MINIMAL_RUNTIME=1 irb -Ilib -rcirct/dsl`. From `packages/circt-rb`,
open the same shell with the two local load paths.

```sh
RHDL_MINIMAL_RUNTIME=1 irb -Igems/circt-core/lib -Igems/circt-dsl/lib -rcirct/dsl
```

Paste the following into the shell, or save it as `inverter.rb`.

```ruby
require 'circt/dsl'

class Inverter < CIRCT::Component
  input :a
  output :y
  behavior { y <= ~a }
end

dut = Inverter.new('inv')
dut.set_input(:a, 0)
dut.propagate
raise unless dut.get_output(:y) == 1
```

The same simulation runs with RubyGems disabled.

```sh
RHDL_MINIMAL_RUNTIME=1 ruby --disable-gems -Igems/circt-core/lib -Igems/circt-dsl/lib inverter.rb
```

## Set up the SDK

The SDK bundle builds the `fiddle` extension. Install a C compiler, Make
and libffi headers (`build-essential libffi-dev` on Debian or Ubuntu).
CI uses Ruby 3.3. From the workspace root, run `bundle install` and
`bundle exec rake packages:check` to test the SDK and board gems together.

To work on just the SDK, keep `circt-host` and `circt-runtime` beside
`circt-rb` with Git symlinks enabled. This is the layout under `packages/`.
Run the following from the workspace root.

```sh
cd packages/circt-rb
bundle install
bundle exec circt --help
ruby test/packages.rb
```

The Gemfile resolves every SDK gem from `gems/`. The test builds the gems
in strict mode, verifies their installed files and runs each entry point,
the CLI and the reference interpreter in fresh Ruby processes. Run it with
plain `ruby` after installing the bundle. It needs no CIRCT or Rust toolchain.

## Compile and simulate

Install the shared-library distribution of
[firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
and put its `bin` on PATH. The typed host needs its C API headers and
libraries and a C++17 compiler. The full workspace also provides
`bundle exec rake deps:circt` from its root. To use Rust, install stable Rust and run
`bundle exec circt-native build rust interpreter` once, then start a fresh
Ruby process. Save the following as `half_adder.rb` and run
`bundle exec ruby half_adder.rb`.

```ruby
require 'circt/components'
require 'circt/sim/rust'
require 'circt/test'

design = CIRCT.compile(CIRCT::HDL::HalfAdder, frontend: :ruby)
CIRCT::Session.open(design, backend: :interpreter) do |sim|
  CIRCT::Test.check(sim, [
    { inputs: { a: 1, b: 0 }, outputs: { sum: 1, cout: 0 } },
    { inputs: { a: 1, b: 1 }, outputs: { sum: 0, cout: 1 } }
  ])
end
```

A session opened with a block closes on return or error. For clocked
circuits use `sim.step(:clk)` or pass `commit: true` on a test vector that
drives a rising edge. The [counter check](test/conformance.rb) reuses one
set of vectors on a Ruby component and a saved, reloaded model with an
empty PATH. Use `CIRCT::Codegen.verilog(design)` to export a verified design.

## Select packages

`require 'circt'` loads the SDK, including the built-in simulator adapters.
A focused require loads only its dependencies. Example machines live in
[their own gems](../circt-rb-examples/README.md).

| Gem | Require | Main interface |
| --- | --- | --- |
| [circt](gems/circt) | `circt` | SDK umbrella and `rhdl` compatibility |
| [circt-core](gems/circt-core) | `circt/core` | Compiler, design, verifier and host |
| [circt-import](gems/circt-import) | `circt/import` | Typed import reports, VHDL and mixed sources |
| [circt-raise](gems/circt-raise) | `circt/raise` | MLIR to editable Ruby components |
| [circt-synth](gems/circt-synth) | `circt/synth` | Gate lowering |
| [circt-dsl](gems/circt-dsl) | `circt/dsl` | Ruby hardware classes and pure interpreter |
| [circt-components](gems/circt-components) | `circt/components` | Component library |
| [circt-sim](gems/circt-sim) | `circt/sim` | Models, sessions, registry and native build CLI |
| [circt-sim-rust](gems/circt-sim-rust) | `circt/sim/rust` | Interpreter, JIT and compiler |
| [circt-sim-arcilator](gems/circt-sim-arcilator) | `circt/sim/arcilator` | Arcilator |
| [circt-sim-verilator](gems/circt-sim-verilator) | `circt/sim/verilator` | Verilator |
| [circt-sim-gates](gems/circt-sim-gates) | `circt/sim/gates` | Gate-level lane simulators |
| [circt-test](gems/circt-test) | `circt/test` | Reusable pin vectors |
| [circt-diagram](gems/circt-diagram) | `circt/diagram` | Schematics, hierarchy and SVG |
| [circt-debug](gems/circt-debug) | `circt/debug` | Probes and breakpoints |
| [circt-tui](gems/circt-tui) | `circt/tui` | Interactive terminal debugger |
| [circt-cli](gems/circt-cli) | `circt/cli` | `circt` command and task classes |

The SDK preserves existing `RHDL::` classes. For example, `CIRCT::HDL`
and `RHDL::HDL` refer to the same component library. Existing scripts can
use `require 'rhdl'`. The workspace also provides `bundle exec rhdl`. New callers can
use `require 'circt/examples/cpu8'` for the optional educational CPU.

## Build a gem

Build from a gem's directory with Git symlinks enabled. To build
`circt-core`, check out `circt-host` beside `circt-rb`. For
`circt-sim-rust` and `circt-sim-gates`, also check out `circt-runtime`
beside `circt-rb`. Missing native source trees cause the build to fail.
The gemspecs materialize their source files in the package. Consumers of a
built gem need no checkout links. From the workspace root, run

```sh
cd packages/circt-rb/gems/circt-core
gem build --strict circt-core.gemspec
```

See the [workspace checks](../circt-workspace/README.md) for cross-package
tests, the [developer guide](../circt-docs/README.md) for adding emitters
and backends and the [Ruby guides](../circt-docs/docs/overview.md)
for the language and simulation APIs.
