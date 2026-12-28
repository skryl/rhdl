# Compiling with CIRCT

Ruby, Verilog and mixed HDL frontends compile to the same hierarchical
CIRCT module. An external frontend can also emit HW, Comb and Seq MLIR
directly. The host reads text or compatible bytecode through the MLIR
and CIRCT C APIs, verifies it and selects a top. A `Design` retains the
verified bytecode, locations and original assembly. [Architecture](overview.md)
shows where inspection, regeneration and simulation branch off.

Each backend selects its own lowering. The Rust interpreter, JIT and compiler
consume a compact, versioned execution plan (`.rhdp`). Arcilator lowers a
copy to LLVM. Verilator compiles the SystemVerilog emitted by firtool.
The optional [gate backend](gate_level_backend.md) runs CIRCT Synth passes.
Elaborating a Ruby component captures its parameters, memory contents,
input defaults and child instances before any of these choices.

## Set up the workspace

The commands in these guides use the root of
the [RHDL checkout](https://github.com/skryl/rhdl/blob/codex/circt-reorg/README.md#projects). The branch contains the SDKs,
runtimes, examples and applications under `packages/`. Use a filesystem
and Git configuration that support symbolic links.

```bash
git clone --branch codex/circt-reorg https://github.com/skryl/rhdl.git
cd rhdl
```

Run `bundle install` here to use the CLI and Rake tasks. The
[Ruby reference example](#ruby-reference-and-backend-parity) works without
Bundler or CIRCT. For board imports and operating system builds, initialize
the [reference sources](#reference-sources) you need.

## Install the compiler

After [setting up the workspace](#set-up-the-workspace) and installing the
bundle, run these commands.

```bash
bundle exec rake deps:circt
export PATH="$HOME/.local/bin:$PATH"
circt-opt --version
firtool --version
```

The supported distribution is `firtool-1.143.0`. On Linux, include
`$HOME/.local/lib` in `LD_LIBRARY_PATH` if your loader needs it. A missing
tool, a mismatched release or invalid MLIR stops compilation. The
[import CLI](cli.md#import-command) also uses `circt-verilog` for Verilog and
GHDL for mixed VHDL designs. Arcilator is required for the Arcilator runners.
Use `bundle exec rake deps:install` for the wider development toolchain.

Both setup tasks use a C++17 compiler and the matching CIRCT shared libraries
to build the inspection and conversion hosts. Only the import stages that
need conversion passes load the larger set of libraries. The hosts are
cached in `$XDG_CACHE_HOME/rhdl/circt` or `~/.cache/rhdl/circt`. Changes to
their sources, compiler command or pinned CIRCT release cause a rebuild
on use.

Pure Ruby simulation and reopening a compatible saved model require no
CIRCT installation. Build the native simulator
extensions with `bundle exec rake native:build native:check` before using
the Rust engines. Parsing a new design, including a bytecode file, requires
the pinned compiler.

## Migrating from 1.x

See the [API migration table](https://github.com/skryl/rhdl/blob/codex/circt-reorg/CHANGELOG.md#circt-api-migration) for the earlier calls and their replacements.
Use `component.to_ir` for MLIR text, `component.to_circt_nodes` for a
typed module, `component.to_flat_circt_nodes` for flattened operations and
`RHDL::Sim::Backends.default.build(design, backend: :interpreter)` for a
reusable native model.
`component.to_firrtl` exports FIRRTL and `component.to_verilog` calls
firtool on the full hierarchy.

Here `component` is a component class. The module functions
`RHDL::Codegen.mlir`, `.firrtl` and `.verilog` also accept a component
instance and use its parameter values. For a design that references child
modules, use `to_mlir_hierarchy` when writing a standalone MLIR file.

Use `RHDL::Codegen::CIRCT::Design.from_instance(board)` to compile a board
after loading its memories. The design captures the parameters and memory
contents of the board and its declared children at that point. Two otherwise
identical ROM instances with different images get separate definitions.
Load the next image into the instance and compile again to get a new design.

## Compile once and run

The following example builds a five-bit inverter, tests it and saves its
model directory for another Ruby process.

```ruby
require 'rhdl'
require 'rhdl/sim/session'

design = RHDL::HDL::BitwiseNot.to_circt_design(top_name: 'invert', parameters: { width: 5 })
File.write('invert.mlir', design.mlir)
File.write('invert.v', RHDL::Codegen.verilog(design))
model = RHDL::Sim::Backends.default.build(design, backend: :interpreter, cache: 'build', debug: true)
RHDL::Sim::Session.open(model) do |sim|
  sim.poke('a', 2).evaluate.expect('y', 29)
end
File.write('invert.path', File.dirname(model.path))
```

The runtime only needs the appropriate simulator and the saved directory.
Keep the manifest and the model together. Only open artifacts from trusted
sources. Content hashes detect corruption and stale files.

```ruby
require 'rhdl/sim/session'

model = RHDL::Sim::Model.load(File.read('invert.path'))
RHDL::Sim::Session.open(model) do |sim|
  sim.poke('a', 31).evaluate.expect('y', 0)
  p model.origins('y')
end
```

For a one-off test use `Session.open(design, backend: :verilator)` inside
`RHDL::Sim`. A block closes the runtime even when an assertion fails.
`step(:clk_a, :clk_b)` drives both low, settles the design, raises both clocks
and commits their state together. Use `reset(:rst_n, clock: :clk, active_low: true)`
for a synchronous active-low reset. Evaluate during an asynchronous pulse
to observe it between clock edges. Check `sim.capabilities` before requesting
optional features. Unsupported operations raise `RHDL::Sim::Unsupported`.

The session drives input ports only. Use `peek` to inspect outputs and,
on runtimes with `:internal_probes`, internal signals. On a runtime with
`:trace`, `sim.trace { |dut| dut.step(:clk) }` returns VCD text with one
sample per settled evaluation and commit. The block stops recording even
if an assertion fails. In a shell, call `sim.trace`, issue commands and
use `sim.finish_trace` to collect the VCD.

The manifest records the selected top and port widths, source and model
digests, backend, profile, tool versions, target, options and ABI. A second
top in the same file gets a distinct model ID. The default cache lives
under `$XDG_CACHE_HOME/rhdl/models` or `~/.cache/rhdl/models`.

The board runners keep build directories for their C++ device wrappers.
[BuildManifest](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rb/gems/circt-core/lib/rhdl/codegen/build_manifest.rb) checks the HDL,
included headers, compiler versions and build options before reusing a
binary. A changed file invalidates the cache even if its timestamp stays
the same. Each Arcilator receipt covers both the executable model and its
state layout. A missing receipt, mismatched layout or damaged library
triggers a rebuild. If compilation fails, the runner reports the failure.

AO486 imports each CPU into a process-specific workspace. Its self-contained
MLIR and SystemVerilog exports have stable names in the build manifest so
workers can share byte-identical models. Arcilator compiles a private
copy of the MLIR with temporary workspace locations stripped. That same
copy supplies the manifest hash. The original locations remain available
to the debugger and raiser. Headers and other path-dependent inputs keep
their original paths. The manifest checks hashes again before publishing
a successful build.

`design.top` and `design.modules` expose typed views. `design.flat` exposes
a connected view for inspection. Use `RHDL::Codegen.mlir(design)` for the
complete unit, `RHDL::Codegen::Schematic.bundle(design: design)` for
schematics and `RHDL::Sim.gate_level(design, lanes: 1)` for gate simulation.
Gate port names include the top symbol, such as `invert.a` and `invert.y`.

### Backend capabilities

| Session backend | Model | Supported observations |
| --- | --- | --- |
| `:interpreter`, `:jit`, `:compiler` | Rust execution plan | Ports, internal probes and VCD traces |
| `:arcilator` | Shared library built from LLVM | Scalar input and output ports from 1 to 64 bits |
| `:verilator` | Shared library built from SystemVerilog | Scalar input and output ports from 1 to 64 bits |

The two RTL adapters require portable identifiers. The Arcilator session
supports an asynchronous reset on a single isolated register domain with
a top-level reset and clock. It rejects mixed domains and memories in that
case. When Arcilator reports an initializer, a fresh model runs it once
before the first evaluation. The board wrappers use the same convention.
A hardware reset can load a different value from the power-on preset.

The built-in sessions provide no generic checkpoint format. A plugin can
declare `:checkpoint` and implement `checkpoint` and `restore`. The browser
uses board-specific snapshots with model and layout checks. Build browser
artifacts on the host with `bundle exec rake web:build`. A Rust JIT model
requires a native host.

### Legacy payloads

Existing saved JSON can still be opened with
`RHDL::Sim::Native::IR::Simulator.new(json, input_format: :circt)`.
`design.runtime_json` and `component.to_circt_runtime_json` are explicit
compatibility exports. Decimal strings represent integers too large for a
64-bit JSON number. Older payloads can lack asynchronous reset metadata.
Recompile from source to capture pulses between edges.

| Compatibility path | Regression coverage |
| --- | --- |
| Saved v1 JSON, including nested expressions and automatic format detection | [Native input formats](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/sim/native/ir/ir_simulator_input_format_spec.rb) |
| Pre-profile HW module signatures with an arrow return type | [Raising historical and current assembly](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/codegen/circt/raise_spec.rb) |
| Diagnostic import of an incomplete library with external modules | [Top selection and verification errors](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/codegen/circt/api_spec.rb) |
| Explicit fragment cleanup for older importers | [Import cleanup](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/codegen/circt/import_cleanup_spec.rb) |

The [plan tests](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/sim/native/ir/plan_spec.rb) disable the legacy
assembly reader, flattener and JSON exporter while compiling registers from
Ruby and independent MLIR.

## Extending the toolchain

An emitter receives the input plus a `top:` keyword and any frontend options.
It can return HW MLIR text, compatible bytecode or a
`Compiler::Emission` with source files, provenance and hints. A cached
`Design` must match an explicitly requested top. If an external program
writes MLIR or bytecode to a file, use the built-in frontend directly.

```ruby
design = RHDL::Codegen::CIRCT::Compiler.new.compile(
  File.binread('board.mlir'), frontend: :mlir, top: 'Board',
  files: ['src/board.js'], provenance: { emitter: 'my-js-emitter' }
)
```

Provide the files used by the emitter so the compiler can record their
digests. Pass a previously saved [source map](#operation-source-maps) with
`hints:` to recover verified names while raising. A changed source file
invalidates the hints even if the MLIR bytes are unchanged.

A backend registers a builder, supported profiles, targets and capabilities.
The builder's `build` method returns a model. Its `open` method creates an
independent runtime. Each registry is local to the caller.

Try the [JavaScript adder](https://github.com/skryl/rhdl/blob/codex/circt-reorg/examples/frontends/adder.mjs) with the
[truth table backend](https://github.com/skryl/rhdl/blob/codex/circt-reorg/examples/backends/truth_table.rb) from the checkout.

```ruby
require 'rhdl'
require 'open3'
require_relative 'examples/backends/truth_table'

compiler = RHDL::Codegen::CIRCT::Compiler.new
compiler.register(:js) do |bits, **|
  mlir, status = Open3.capture2e('node', 'examples/frontends/adder.mjs', bits.to_s)
  raise mlir unless status.success?
  mlir
end
design = compiler.compile(3, frontend: :js)
registry = RHDL::Sim::Backends.new
registry.register(:table, TruthTable::Builder.new, capabilities: [:signals])
RHDL::Sim::Session.open(design, backend: :table, registry: registry) do |sim|
  sim.poke(:a, 7).poke(:b, 6).evaluate.expect(:sum, 13)
end
```

The sample tabulates a small combinational circuit with the Rust interpreter
at build time. Its saved model runs in Ruby. For larger designs choose a
built-in backend from `:interpreter`, `:jit`, `:compiler`, `:arcilator` or
`:verilator`. To reuse that same JS frontend, pass the same `design` to
`RHDL::Sim::Session.open(design, backend: :interpreter)` with a block.

### Operation source maps

`design.debug_map.resolve('second__y')` follows an instance path to the
source spans of its driving operation. `debug_map.to_h` returns version 1
of the map. Its `fingerprint` is the SHA-256 digest of the verified bytecode.
That lets a map follow a design from MLIR text to saved bytecode.
`design.fingerprint` also identifies the original compiler input, so the
two representations have distinct build provenance. The map includes
the top symbol, file digests, operation IDs in the form `module/index`, kinds, operands, typed results,
origins and a signal-to-operation index. Fused locations can carry several
origins. Build with `debug: true` to store the map in `sources.json`.
`model.origins(signal)` then works after reload. The older
`design.source_map` tracks module sources and reuse during elaboration.

The simulator, schematic and source map use the same physical names.
A top-level input named `u__y` keeps its name when instance `u` also has
an output named `y`. That output becomes `u__y_2`, or `u__y_3` if the first
suffix is already used. Inspect the schematic's `live_name` or the flat
view to find the actual name. An identity module links its output back
through the input to the original driver, even for forward references.
Location annotations on a terminator stay in the operation record and
cannot rename a pin.

To propose a wire name during raising, add a `hints` array to a copy of
the map, for example `[{"operation":"Select/0","name":"selected_word"}]`.
Pass the map as `hints:` to `Design.from_mlir`. The raiser currently accepts
a single safe name for an exactly matching `comb.mux` with matching source
digests. Stale or conflicting hints are ignored. Hints cannot rewrite the
logic or execute source text.

## Import and regeneration

Use `RHDL::Codegen::CIRCT::Design.from_mlir(text, top: 'top')` for a
complete unit. Pass the resulting design to each backend to preserve its
top selection. To inspect or raise a library with multiple independent
roots, use `RHDL::Codegen.import_circt_mlir(bytes)` or
`RHDL::Codegen.raise_circt_sources(bytes)`. Both accept verified MLIR text
and bytecode. Select an explicit top before compiling a model.
The compiler also accepts `:verilog`, `:systemverilog`, `:mixed`, `:vhdl`,
`:mlir` and `:ruby` frontends. Use `RHDL::Codegen.import_circt_mlir` for
diagnostics about partial libraries and external modules. Execution requires
bound dependencies. Each backend reports unsupported operations separately.

The CLI and programmatic compiler use `circt-verilog` to elaborate the
original translation unit into Moore IR. The host preserves explicit scalar
declaration values and untimed blocks of constant assignments as LLHD
signal initializers. After `--llhd-deseq` it follows the signal's driver
to attach the preset to the inferred register. Doing this before CIRCT
simplifies the signals keeps one-bit outputs live and preserves initial
values even when a reset is tied high. The host passes bytecode between
stages. Includes, generated scopes and same-named variables in different
modules keep their own source locations.

Mixed imports use Verilog line directives for the original files and the
statement locations emitted by GHDL. Only declared VHDL inputs can supply
those locations. A line without an origin keeps a stable `generated_vhdl/`
label. Columns on synthesized statements describe the generated Verilog.
Relative file names are resolved from the compiler working directory.

The Verilog, SystemVerilog and mixed-language paths share a normalization
step with CLI import and Arcilator preparation. CIRCT resolves signals,
recognizes registers, unrolls bounded loops and converts branches to muxes.
For remaining LLHD processes the host matches the observed signals and
their prior values by SSA identity. It keeps an asynchronous reset only on
the registers assigned in the reset arm. For a direct input sampled on
both edges of one clock, it uses two edge-triggered registers and a mux.
A zero extension on an unsigned loop index can be removed when the limit
fits the narrower type. CIRCT still has to prove a static trip count.

The [AO486 RAM models](https://github.com/skryl/rhdl/tree/codex/circt-reorg/examples/common/memories) keep writes synchronous
and reset a packed flag for each word. A cleared word reads as zero until
it is written. Masked writes merge against that zero value so the first
partial write cannot reveal stale bytes. The [RAM regression](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/examples/ao486/import/shared_memory_primitives_spec.rb)
checks this at address 253 through direct import and regenerated Ruby.

The supported profile models settled two-state hardware. Real delays,
unmatched event controls and unresolved multiple drivers produce errors.
Use `wired_or: ['module_name.bus_name']` only when the source establishes
wired OR semantics. The Game Boy importer lists the six sprite buses for
which inactive drivers reduce to zero. The compatibility reader remains
available for historical arrow signatures, explicitly requested fragment
cleanup and diagnostics on incomplete translation units. An absent top
in an otherwise valid library produces a closure diagnostic and retains
the typed definitions for partial output. A verifier error in a complete
unit is fatal even when the caller has listed external modules.

Ruby class names, ports and instance identifiers must stay distinct after
conversion. For example, `way.0` and `way_0` both become `way_0`. Raising
reports `raise.name` with both original names and emits no classes for
that unit. The verified design is still available for direct simulation.

Raising is optional. To test regeneration, use
`RHDL::Codegen.raise_circt_components(design, strict: true)`, then compile
the generated class with `to_circt_design(fresh: true)`. This forces new
MLIR from the generated Ruby. The original design remains usable if raising
fails. Compare the same stimulus in the standalone Ruby interpreter and
compiled sessions. Call `propagate` on the Ruby top after each change of
inputs or clock levels. A synchronous read concurrent with a write sees the
old word. An asynchronous read sees the new word after the update.

A `seq.compreg` reset is synchronous. For `seq.firreg`, RHDL preserves
`reset sync` and `reset async`. A synchronous reset may select a variable
input on the clock edge. An asynchronous reset needs a constant reset
value. Set `reset_kind: :sync` in a Ruby `sequential` block to request
a synchronous reset. The DSL default remains `:async`.

Dynamic reads of a constructed array use a balanced tree of unsigned
index comparisons. For example, a 1,024-word array needs ten selector
levels. Unused index patterns return zero for both constant and variable
reads of these arrays.

For `seq.firmem`, the runtime supports zero- or one-cycle reads and
one-cycle writes. A one-cycle read samples the previous word before
writes on that edge and holds the last value while disabled. A disabled
zero-cycle read returns zero. CIRCT can give several memory banks the
same name hint. Their distinct SSA results keep the banks separate.
Full-word writes work even when the memory type declares a mask width.
Strict import rejects partial write masks, unsupported latency settings
and write-through (`new`) semantics.

Check `success?` before using a raise result. A failed strict import
produces diagnostics without installing its partial modules in the
caller's namespace.

To add a wrapper to a saved design, pass a block to `Design.from_mlir`.
It receives the frozen, verified design and returns a new module that
instantiates its top. For example, if `Board` declares an instance named
`cpu` of module `cpu_core`, bind its interface to the saved core.

```ruby
board = RHDL::Codegen::CIRCT::Design.from_mlir(text, top: 'cpu_core') do |imported|
  Board.build_circt_module(children: { cpu: imported.top })
end
```

RHDL places the wrapper next to the imported top in its original scope.
This keeps the input module bodies, file-level aliases and enclosing
attributes intact. RHDL verifies the complete assembly again.
`board.source_map` records which modules came from the input and which
were generated.

A raised class can retain its original operations. Pass `core_mlir_path:`
to reuse the verified scope when the file and every reachable Ruby
declaration are unchanged. CIRCT selects the hierarchy from text or
bytecode, keeping file-level aliases and attributes together. Editing a
child invalidates reuse of that scope. Pass `fresh: true` to rebuild every
definition from the Ruby declarations. Inspect `design.source_map` for the
origin of each module. Use the [web build guide](web_simulator.md#build-pipeline) to refresh
and verify the precompiled browser runtimes when a design changes.

### Round-trip a counter

To check the Ruby emitter independently of the saved MLIR, export a
counter, import the Verilog, then load only the raised Ruby file into a
new process. Check the source map before using the regenerated MLIR.

```bash
work=$(mktemp -d)
bundle exec rhdl export --lang verilog --out "$work" --top my_counter RHDL::HDL::Counter
bundle exec rhdl import --mode verilog --input "$work/my_counter.v" \
  --out "$work/raised" --top my_counter
bundle exec ruby -rrhdl -r"$work/raised/my_counter.rb" -e '
  design = MyCounter.to_circt_design(fresh: true)
  abort "unexpected source" unless design.source_map == { "my_counter" => :generated }
  puts design.mlir
'
```

The register in this example has an asynchronous reset. Some Verilog
exports also check that reset in an `initial` block. RHDL recognizes a
duplicate reset when the signal, polarity, target and value agree.
A conflicting conditional initializer fails strict import. It cannot
safely be converted into an unconditional power-on value.

## Verify the transition

Start in the [workspace](#set-up-the-workspace). The HDL checks use
Verilator, GHDL, Arcilator, LLVM and a C++ compiler. For SPARC64, put
`llvm-objcopy`, `ld.lld` and a SPARCV9-capable `llvm-mc` on `PATH`.
The image builder checks assemblers in path order and skips host-only
copies such as the one in the Linux CIRCT distribution. Use Rust stable
for native compilation and Bun for the browser tests.

```bash
bundle exec rake deps:install
export PATH="$HOME/.local/bin:$PATH"
export LD_LIBRARY_PATH="$HOME/.local/lib:${LD_LIBRARY_PATH:-}"
bundle exec rake native:build native:check
```

The Apple II diagnostic ROM is distributed separately. Download
[apple2dead.bin v1.0.1](https://github.com/misterblack1/appleII_deadtest/releases/download/v1.0.1/apple2dead.bin)
and set `RHDL_APPLE2_DEADTEST_ROM` to its absolute path. The netlist
test verifies the digest before executing it.

### Reference sources

The workspace tracks the upstream hardware and operating systems separately
from `packages/`. For a single board, pass only its path after `--`.
The integration tests use the four reference designs and xv6.

```bash
git submodule update --init --recursive -- \
  examples/apple2/reference examples/gameboy/reference \
  examples/ao486/reference examples/sparc64/reference \
  examples/riscv/software/xv6
```

The [Linux build](riscv.md#linux-workflow) also needs
`git submodule update --init --recursive -- examples/riscv/software/linux`.
The prebuilt kernel in the workspace can run without fetching that source.

### Ruby reference and backend parity

[The accumulator fixture](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/fixtures/circt/accumulator.rb) uses a
fixed seed, explicit overflow and hold cases and a reset pulse between
clock edges. It checks every observation against independent arithmetic.
Run the reference from the checkout without installing gems or CIRCT.

```bash
RHDL_MINIMAL_RUNTIME=1 ruby --disable-gems -Ilib spec/fixtures/circt/accumulator.rb
```

The [short reference test](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/dsl_minimal_runtime_spec.rb)
runs in its own Ruby process with an empty executable search path. CI
runs it before installing the compiler and verifies that no simulator
extension or compiler bridge loads, even after the last edge.

After installing the compiler and simulators, run
`bundle exec rspec spec/rhdl/sim/session_spec.rb` to apply the same 514
observations to all five backends. A failure reports the backend, seed,
cycle, pins and differing value. Keep directed [memory](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/codegen/circt/memory_parity_spec.rb)
and [reset](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/rhdl/codegen/circt/register_preset_spec.rb) cases
alongside the shared stimulus when extending the supported operations.

### Test levels

Pick the smallest command that exercises the changed behavior. If a
change affects one example, pass its file or line to RSpec directly.
For example, `bundle exec rspec spec/rhdl/cli/rakefile_interface_spec.rb`
checks the Rake interface. If the relevant example is slow, use its
documented flags and target it directly. There is no need to start a
whole level just to run that example.

| Level | Scope | Example |
| --- | --- | --- |
| `short` | Fast DSL, primitive, compiler, CLI and component tests | `bundle exec rake 'spec:short[gameboy]'` |
| `med` | Short plus ordinary integration, backend and CPU tests | `bundle exec rake 'pspec:med[riscv]'` |
| `full` | All files, slow tests, full-chip builds, firmware and long parity checks | `bundle exec rake 'pspec:full[sparc64]'` |

Omit the bracketed scope to run a level across the repository. The
available scopes are `all`, `lib`, `hdl`, `ao486`, `gameboy`, `mos6502`,
`apple2`, `riscv` and `sparc64`. Each level supports `spec` for a single
process and `pspec` for parallel workers. Bare `bundle exec rake`,
`bundle exec rake spec` and `bundle exec rake pspec` default to short.
The [browser suite](web_simulator.md#run-tests) uses the same level names.

The [file groups](https://github.com/skryl/rhdl/blob/codex/circt-reorg/spec/support/spec_levels.rb) use observed runtimes
and cold setup costs. Selection happens before RSpec loads the files.
These repository-wide runs used three workers, seed 45412 and strict
pending checks on separate clean checkouts. Times exclude installation.

| Command | Files | Examples | Elapsed time |
| --- | ---: | ---: | ---: |
| [`bundle exec rake pspec:short`](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867253) | 163 | 2,329 | 46.5 seconds |
| [`bundle exec rake pspec:med`](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867284) | 364 | 5,414 | 4 minutes 42 seconds |
| [`bundle exec rake pspec:full`](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561866866) | 648 | 6,820 | 3 hours 40 minutes |

Seven additional suite loaders are available as explicit file paths.
Directory runs exclude them to avoid repeating examples. Parallelism,
cached hardware builds and the host affect these estimates.
The groups are checked in so that a clean checkout gets the same coverage.
New files default to med outside matching path groups. Keep very
expensive examples tagged `:slow` and put files with heavy setup in
`FULL_ONLY`. Use `SPEC_OPTS=--dry-run bundle exec rake spec:full` to check
discovery without executing the examples.

An explicit scope without a level, such as `'pspec[all]'`, keeps the
original non-slow coverage including expensive builds. The unqualified
`spec` and `pspec` tasks also preserve the explicit
`INCLUDE_SLOW_TESTS=1` opt-in. Named short and med runs clear inherited
slow-test options. Full sets all four portable opt-ins, including
non-Verilator Game Boy parity and the Linux compiler cases.

To replay the order within a failing worker, use the same file selection
and worker count. Set `RSPEC_SEED=45412` before the Rake command, replacing
the example number with the worker's reported seed. For a standalone RSpec
run, `--seed 45412` takes precedence over the environment setting. Set
`RHDL_FAIL_ON_PENDING=1` when all dependencies are installed to treat
any skipped or pending example as a failure. Filters still select which
examples run.

### Continuous integration

To run the main [integration checks](https://github.com/skryl/rhdl/blob/codex/circt-reorg/.github/workflows/tests.yml)
locally, initialize the [reference sources](#reference-sources) and run
these commands from the workspace root.

```bash
ruby --disable-gems packages/circt-docs/test/links.rb .
ruby packages/circt-runtime/test/layout.rb
bundle exec rake packages:check packages:contracts
cargo test --locked --manifest-path packages/circt-rs/Cargo.toml
cargo test --locked --manifest-path packages/circt-rs-examples/Cargo.toml
cargo test --locked --manifest-path packages/circt-runtime/Cargo.toml --workspace
(cd packages/circt-js && npm ci --ignore-scripts && npm test)
(cd packages/circt-js-examples && npm ci --ignore-scripts && npm test && npm run test:conformance)
bundle exec ruby packages/circt-rb/test/conformance.rb
bundle exec ruby packages/circt-runtime/test/conformance.rb --all
(cd packages/circt-visualizer && npm ci --ignore-scripts && npm test)
(cd web && bun install --frozen-lockfile && bun run typecheck && bun run test:short)
(cd web/desktop && bun install --frozen-lockfile && bun run typecheck && bun run test)
bundle exec rake hygiene:check web:check
(cd web && bun run verify:bundle)
git diff --exit-code HEAD -- packages/circt-web/app/components/runner/config/generated_presets.{mjs,ts}
RHDL_FAIL_ON_PENDING=1 bundle exec rake 'pspec[all]'
```

The [shared counter vectors](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-conformance/README.md)
exercise the same waveforms through the JavaScript, Ruby and Rust frontends.
CI also exercises the [startup, worker and renderer tests](web_simulator.md#testing-strategy)
in Chromium.

### Hardware and browser checks

The longer suite includes original HDL comparisons, CPU benchmarks,
disk boots and operating system shells. It can take several hours.
Initialize the [reference sources](#reference-sources) before the full run.
Install Node.js for the external emitter example and a Clang build that
targets WebAssembly with `wasm-ld` for the Arcilator web test. Use a
clean shell without `SPEC_OPTS` filters and check for zero pending examples.
To reproduce the full run above, use the same worker count and seed.
Reduce the worker count on hosts with limited memory.

```bash
RHDL_FAIL_ON_PENDING=1 PARALLEL_TEST_PROCESSORS=3 RSPEC_SEED=45412 bundle exec rake pspec:full
```

For one system, replace `pspec:full` with a scoped task such as
`'pspec:full[gameboy]'` or `'spec:full[sparc64]'`. Each example keeps
its RSpec timeout. The older `'spec[scope]'` runner isolates files in
child processes and renews its watchdog when an example starts. Set
`RHDL_WRAPPED_SPEC_TIMEOUT_SECONDS` to impose a fixed limit on each
of those child processes.

The Game Boy Verilator check compares staged HDL, normalized Verilog
and regenerated Verilog. Enabling its other backends adds Arcilator and
compiled IR to the runtime comparison. The [CPU probe map](https://github.com/skryl/rhdl/blob/codex/circt-reorg/packages/circt-rb-examples/gems/circt-gameboy/lib/circt/examples/gameboy/utilities/import/cpu_probes.rb)
uses the T80 instruction decoder input, the low 16 bits of the first
save-state bus for the program counter and the live CPU data input.
Arcilator observes these ports on a private copy of the MLIR. The native
compiler reads them from the freshly elaborated hierarchy. This keeps
the comparison independent of the temporary register numbers GHDL assigns.

The [Prince of Persia regression](gameboy.md#prince-of-persia-gameplay)
boots the game, plays part of Level 1 and compares LCD output on the
directly imported, freshly raised, staged and handwritten designs. The
handwritten board runs both on Verilator and in the native compiler.

In the [web simulator](web_simulator.md#game-boy-runner), the handwritten hierarchy
produces the Rust compiler input and both external models. Arcilator
compiles the HW/Seq design. Verilator compiles its firtool Verilog export.
All three share the Rust cartridge and LCD interface. `web:check` exercises
each saved state, controller polling and subsequent LCD output. The
[Chromium benchmark](performance.md#game-boy-in-chromium) compares
the shipped backends under the same browser workload.

The AO486 runners import one CPU per process. Verilator compiles
firtool's output from the normalized core, and Arcilator compiles its
MLIR. The AO486 Arcilator build uses Clang to optimize the LLVM IR and
`llc` to generate the object file. Put the `bin` directory installed by
`deps:circt` first on `PATH` to use the matching LLVM tools. The native
runner independently raises that MLIR into Ruby,
regenerates the hierarchy with `fresh: true`, then runs CIRCT
canonicalization and common subexpression elimination before compilation.
The DOS tests boot the chip and check keyboard input at the guest prompt.
The [FreeDOS check](https://github.com/skryl/rhdl/blob/codex/circt-reorg/prd/2026_03_09_ao486_cpu_top_dos_runner_prd.md#repeating-the-long-freedos-check)
also exercises the boot menu and compares CPU and interrupt traces.

The SPARC64 tests compare each acknowledged Wishbone transaction for
Mandelbrot, Game of Life and the prime sieve with a staged Verilator run.
The other paths use staged HDL through Arcilator, the native compiler,
RHDL-generated MLIR through Arcilator and RHDL-generated Verilog through
Verilator. Each run must also reach the expected mailbox result without
unmapped accesses. To check the provenance of the generated inputs alone,
run the following command.

```bash
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/sparc64/integration/raised_source_spec.rb
```

This test elaborates an isolated copy of the generated Ruby hierarchy
and compares it with the actual Arcilator input and the MLIR sent to
firtool. In the dual-core tests, `:imported_ir_compiler` runs a Rust plan
compiled from the original CIRCT import. The separate
`:rhdl_ir_compiler` test copies only the generated Ruby files and
compiles a fresh projection of the RHDL design. Both runs compare
every acknowledged Wishbone transfer with staged Verilog on Verilator.

```bash
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/sparc64/integration/multicore_spec.rb
```

When `:rhdl_mlir` is requested, the runner needs the raised MLIR.
Reimport the design if the normalized file is missing or aliases the raw input.

The [SPARC64 dual-core guest](https://github.com/skryl/rhdl/blob/codex/circt-reorg/examples/sparc64/README.md) runs a
sum of squares on two physical cores. Each core records its hardware
strand ID and its partial sum. Both must read the other core's result
and independently compute 1,027. The tests also park one core deliberately
and corrupt one input to check that neither case can report success.

The xv6 suite runs JIT, dynamic and ahead-of-time compilation for both
scalar and pipelined RISC-V, plus scalar Verilator and Arcilator. Each AOT
test builds an isolated library for its CPU and checks that the library
rejects an unrelated design. The UART test requires the command's output
on its own line and a new shell prompt, so a terminal echo alone cannot pass.

For the full browser checks, activate Emscripten and build the Ruby terminal
before producing the site. Playwright serves only the production files and
requires all [browser prerequisites](web_simulator.md#run-tests).

```bash
bundle exec rake web:mruby web:check
(cd web && bunx playwright install chromium && bun run test:full)
```

The 8-bit CPU suite always checks the compiled store instruction. It
also runs GPU parity automatically on a host with ArcToGPU support and
compatible hardware. On other hosts it reports the missing capabilities
and checks that the GPU backend rejects startup. Use
`bundle exec rake deps:check_gpu` to inspect the toolchain. Set
`RHDL_ENABLE_ARCILATOR_GPU=1` to require actual GPU execution and fail
if any prerequisite is missing.
