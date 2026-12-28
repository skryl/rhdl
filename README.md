# RHDL and the CIRCT workspace

[![Integration tests](https://github.com/skryl/rhdl/actions/workflows/tests.yml/badge.svg?branch=codex%2Fcirct-reorg)](https://github.com/skryl/rhdl/actions/workflows/tests.yml?query=branch%3Acodex%2Fcirct-reorg)

Design hardware in Ruby, JavaScript or Rust and use the same verified
CIRCT MLIR design for simulation, Verilog export and synthesis. Import
existing hardware descriptions, raise them to editable Ruby and recompile
the result. The Ruby interpreter also runs directly in a shell.

This branch keeps the 15 projects in one checkout. The
[developer guide](packages/circt-docs/README.md) shows how frontends
and backends fit together. The [hardware reference](packages/circt-docs/reference.md)
covers the Ruby DSL, components, runners and CLI.

[Open the stable web simulator](https://skryl.github.io/rhdl/) ·
[Run the handwritten Game Boy](https://skryl.github.io/rhdl/?runner=gameboy) ·
[Build the web app locally](packages/circt-docs/docs/web_simulator.md)

## Quick start

Use Git with symlinks enabled. Only the optional reference hardware and
operating system sources use submodules.

```sh
git clone --branch codex/circt-reorg https://github.com/skryl/rhdl.git
cd rhdl
```

Try the Ruby frontend with just Ruby 3.1 or newer.

```sh
RHDL_MINIMAL_RUNTIME=1 ruby --disable-gems -Ilib -rcirct/dsl <<'RUBY'
class Inverter < CIRCT::Component
  input :a
  output :y
  behavior { y <= ~a }
end

gate = Inverter.new('demo')
[0, 1].each do |value|
  gate.set_input(:a, value)
  gate.propagate
  puts "#{value} -> #{gate.get_output(:y)}"
end
RUBY
```

The output is `0 -> 1` and `1 -> 0`. For an interactive session use
`RHDL_MINIMAL_RUNTIME=1 irb -Ilib -rcirct/dsl`.

## Compile and simulate

CI checks the Ruby interpreter on 3.1 and 4.1 and compiles designs on 3.3.
Install Bundler, a C++17 compiler, Make, libffi development headers, stable
Rust and Cargo. Use the workspace Gemfile to select the
local SDK and example gems. The `circt` gem on RubyGems is a verifier preview.
The `rhdl` gem there belongs to a different project.

```sh
bundle install
bundle exec circt --help
bundle exec rake packages:check
bundle exec rake deps:circt
export PATH="$HOME/.local/bin:$PATH"
export LD_LIBRARY_PATH="$HOME/.local/lib:${LD_LIBRARY_PATH:-}"
bundle exec rake native:build native:check
bundle exec ruby packages/circt-docs/examples/frontend.rb interpreter
```

New designs require the pinned [CIRCT](https://circt.llvm.org/) release
`firtool-1.143.0`. The example emits MLIR from a custom frontend and tests
all 16 inputs of a four-bit inverter. Select `jit`, `compiler`, `arcilator`
or `verilator` to use another engine. Verilator requires its own installation.
A saved model can run without CIRCT on its matching runtime. The native
compiler backend also needs Rust and a linker when its code cache is cold.

## Projects

| Area | Projects |
| --- | --- |
| Shared interfaces | [Contracts](packages/circt-contracts/README.md) · [Conformance vectors](packages/circt-conformance/README.md) |
| Compilation and simulation | [Typed C++ host](packages/circt-host/README.md) · [Rust runtime and WASM](packages/circt-runtime/README.md) |
| Ruby | [SDK and interpreter](packages/circt-rb/README.md) · [Hardware examples](packages/circt-rb-examples/README.md) |
| JavaScript | [SDK](packages/circt-js/README.md) · [Examples](packages/circt-js-examples/README.md) |
| Rust | [SDK](packages/circt-rs/README.md) · [Examples](packages/circt-rs-examples/README.md) |
| Applications | [Visualizer](packages/circt-visualizer/README.md) · [Web simulator](packages/circt-web/README.md) · [Desktop](packages/circt-desktop/README.md) |
| Integration | [Workspace](packages/circt-workspace/README.md) · [Documentation](packages/circt-docs/README.md) |

## Board references

Initialize only the inputs you need. For example, the Game Boy import
uses `git submodule update --init --recursive -- examples/gameboy/reference`.
To prepare the reference hardware and xv6 used by CI, run

```sh
git submodule update --init --recursive -- \
  examples/apple2/reference examples/ao486/reference examples/gameboy/reference \
  examples/sparc64/reference examples/riscv/software/xv6
```

The Linux source tree is only needed to rebuild the Linux kernel.
See [board workflows](packages/circt-docs/reference.md#examples)
and the [web simulator guide](packages/circt-docs/docs/web_simulator.md).

## Rake tasks

Run `ruby packages/circt-workspace/verify.rb` to check project boundaries
with just Git and Ruby. Use `bundle exec rake packages:verify` to also
check cross-project links, headings and screenshots.

Start with the tests for the component you changed. The short suite
includes two Apple II audio tests that use Icarus Verilog and the
reference RTL. After installing the [test dependencies](packages/circt-docs/docs/circt.md#verify-the-transition)
and building the native simulators, run

```sh
git submodule update --init --depth 1 -- examples/apple2/reference
RHDL_FAIL_ON_PENDING=1 bundle exec rake spec:short
```

Use `bundle exec rake 'pspec:med[riscv]'` for broader integration
coverage of a board. Reserve `bundle exec rake pspec:full` for the
complete hardware matrix, including long imports, boots and gameplay
tests.

The optional `bundle exec rake packages:matrix` builds the local SDK
archives and compares three frontends on five backends. The
[workspace guide](packages/circt-workspace/README.md) lists prerequisites
and shows how to test a component in isolation. The [command reference](packages/circt-docs/reference.md#rake-tasks)
includes coverage, benchmarks and build tasks.

The [stable release checkpoint](https://github.com/skryl/rhdl/tree/circt-mlir-stable-2026-12-28)
remains available. The original RHDL namespace and CLI continue to work
from this checkout.

[MIT license](LICENSE). Third-party projects and board software retain
their own terms.
