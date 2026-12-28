# CIRCT Ruby SDK

The SDK provides a Ruby hardware frontend, a typed CIRCT compiler interface,
backend plugins and a reference simulator. All 17 gems in this checkout
use `0.1.0.pre.1`. This is a development version. The published `circt`
verifier preview has a smaller API. Use the workspace Gemfile for these
examples. The unrelated `rhdl` package on RubyGems is not required.

## Start in the checkout

Use Ruby 3.1 or newer. CI uses Ruby 3.3. From the monorepo root, run

```sh
bundle install
bundle exec circt --help
bundle exec rake packages:check
```

For the tool-free interactive interpreter, start
`RHDL_MINIMAL_RUNTIME=1 irb -Ilib -rcirct/dsl`. A standalone script can use
`RHDL_MINIMAL_RUNTIME=1 ruby --disable-gems -Ilib script.rb`.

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

## Compile and simulate

Install the pinned CIRCT distribution with `bundle exec rake deps:circt`.
Put its `bin` on PATH. The typed host also needs its C API headers and
libraries and a C++17 compiler. To use Rust, install stable Rust and run
`bundle exec circt-native build rust interpreter` once, then start a fresh
Ruby process. This step is explicit so installing a gem or opening a shell
never runs Cargo.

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
and `RHDL::HDL` refer to the same component library. Existing checkout
scripts can use `require 'rhdl'` and `bundle exec rhdl`. New callers can
use `require 'circt/examples/cpu8'` for the optional educational CPU.

## Build a gem

Build from a gem's directory with Git symlinks enabled. To build
`circt-core`, check out `circt-host` beside `circt-rb`. For
`circt-sim-rust` and `circt-sim-gates`, also check out `circt-runtime`
beside `circt-rb`. Missing native source trees cause the build to fail.
The gemspecs materialize their source files in the package. Consumers of a
built gem need no checkout links.

```sh
cd packages/circt-rb/gems/circt-core
gem build --strict circt-core.gemspec
```

The [workspace checks](../circt-workspace/README.md) build and install the
complete local graph with exact internal versions. See the
[developer guide](../circt-docs/README.md) for adding emitters and backends.
