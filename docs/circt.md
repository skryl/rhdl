# Compiling with CIRCT

RHDL uses CIRCT HW, Comb and Seq operations for design compilation.
A Ruby component is elaborated with its parameters, input defaults and
child instances. RHDL emits the complete hierarchy and verifies it with
`circt-opt` before returning a compiled design. The verified design keeps
the assembly and typed operations together. Flat simulation payloads,
schematics and gate netlists are projections of those operations. Verilog
export passes the hierarchy to `firtool`.

## Install the compiler

From the checkout, after `bundle install`, run these commands.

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

Pure Ruby simulation and running an existing runtime JSON payload need no
CIRCT tools. To run a native engine, first build the extension with
`bundle exec rake native:build native:check`. Loading MLIR text, including
through the native simulator's Ruby API, requires the compiler.

## Migrating from 1.x

See the [API migration table](../CHANGELOG.md#circt-api-migration) for the earlier calls and their replacements.
Use `component.to_ir` for MLIR text, `component.to_circt_nodes` for a
typed module, `component.to_flat_circt_nodes` for flattened operations and
`component.to_circt_runtime_json` for the native payload.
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

```ruby
require 'rhdl'
require 'rhdl/sim/native/ir/simulator'

design = RHDL::HDL::BitwiseNot.to_circt_design(top_name: 'invert', parameters: { width: 5 })
File.write('invert.mlir', design.mlir)
File.write('invert.json', design.runtime_json)
File.write('invert.v', RHDL::Codegen.verilog(design))

sim = RHDL::Sim::Native::IR::Simulator.new(design, backend: :interpreter)
begin
  sim.poke('a', 2)
  sim.evaluate
  raise 'unexpected output' unless sim.peek('y') == 29
ensure
  sim.close
end
```

`design.top` and `design.modules` expose the verified typed hierarchy.
`design.flat` preserves the bound inputs of each child. Reuse the immutable
design for several exports. A new call to `to_circt_design` rechecks the
elaboration so that changed declarations and memory images invalidate
reuse. The first compile in a process also checks the installed tool version.

Pass the same design to `RHDL::Codegen.mlir` for the complete translation
unit, `RHDL::Codegen::Schematic.bundle(design: design)` for the hierarchy
or `RHDL::Sim.gate_level(design, lanes: 1)` for gate-level execution.
Gate-level port names start with the bound top symbol, such as `invert.a`
and `invert.y`. Set the top name and parameters when compiling. Changing
either requires a new design.

In another process, `RHDL::Sim::Native::IR::Simulator.new(File.read('invert.json'))`
loads the existing payload without invoking CIRCT. When consuming this JSON
outside RHDL, accept decimal strings for integer values beyond the range of
a 64-bit JSON integer. This includes literals, reset values and initial memory
words. Decode each word at its declared bit width.

A clocked process with an asynchronous reset also carries an
`async_reset` object. Its `signal`, `active_low` and `values` fields tell
the simulator which registers to clear when you call `evaluate` or `tick`
between clock edges. Evaluate once while the pulse is asserted. Older
payloads without this field still load. Recompile the design to capture
pulses between edges.

## Import and regeneration

Use `RHDL::Codegen::CIRCT::Design.from_mlir(text, top: 'top')` for a complete
supported design. Use `RHDL::Codegen.import_circt_mlir` to inspect diagnostics
when importing a library, a partial hierarchy or declared external modules.
CIRCT verification checks the MLIR. RHDL's strict import also checks that the
operations have supported semantics for raising and execution. The Game Boy,
AO486 and SPARC64 runtime importers use strict mode. A construct can be valid
CIRCT and still fail this check. For example, the native engines cannot
execute arbitrary SystemVerilog in `sv.verbatim`.

A `seq.compreg` reset is synchronous. For `seq.firreg`, RHDL preserves
`reset sync` and `reset async`. A synchronous reset may select a variable
input on the clock edge. An asynchronous reset needs a constant reset
value. Set `reset_kind: :sync` in a Ruby `sequential` block to request
a synchronous reset. The DSL default remains `:async`.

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
to reuse unchanged source text, or `fresh: true` to regenerate from the
Ruby declarations. Inspect `design.source_map` to see which modules reused
text. Use the [web build guide](web_simulator.md#build-pipeline) to refresh
and verify the precompiled browser runtimes when a design changes.

## Verify the transition

Use a checkout with its submodules initialized. The HDL checks use
Verilator, GHDL, Arcilator, LLVM and a C++ compiler. For SPARC64, put
`llvm-objcopy`, `ld.lld` and a SPARCV9-capable `llvm-mc` on `PATH`.
The image builder checks assemblers in path order and skips host-only
copies such as the one in the Linux CIRCT distribution. Use Rust stable
for native compilation and Bun for the browser tests.

```bash
git submodule update --init --recursive
bundle install
bundle exec rake deps:install
export PATH="$HOME/.local/bin:$PATH"
export LD_LIBRARY_PATH="$HOME/.local/lib:${LD_LIBRARY_PATH:-}"
bundle exec rake native:build native:check
```

The Apple II diagnostic ROM is distributed separately. Download
[apple2dead.bin v1.0.1](https://github.com/misterblack1/appleII_deadtest/releases/download/v1.0.1/apple2dead.bin)
and set `RHDL_APPLE2_DEADTEST_ROM` to its absolute path. The netlist
test verifies the digest before executing it.

To repeat the default CI checks locally, run the following from the repository root.

```bash
for engine in ir_interpreter ir_jit ir_compiler; do
  cargo test --locked --manifest-path "lib/rhdl/sim/native/ir/$engine/Cargo.toml" || exit 1
done
(cd web && bun install --frozen-lockfile && bun run typecheck && bun run test)
bundle exec rake hygiene:check web:check
bundle exec rake pspec
```

### Hardware and browser checks

The longer suite includes original HDL comparisons, CPU benchmarks,
disk boots and operating system shells. It can take several hours. The
example below limits the number of test workers to reduce peak memory
during simultaneous hardware builds.

```bash
INCLUDE_SLOW_TESTS=1 RUN_SLOW_TESTS=1 \
  RHDL_ENABLE_NON_VERILATOR_GAMEBOY_PARITY=1 RHDL_LINUX_INCLUDE_COMPILER=1 \
  PARALLEL_TEST_PROCESSORS=2 bundle exec rake pspec
```

For one system, replace `pspec` with a quoted scope such as
`'pspec[gameboy]'` or `'spec[sparc64]'`. The latter runs sequentially.
The Game Boy Verilator check compares staged HDL, normalized Verilog
and regenerated Verilog. Enabling its other backends adds Arcilator and
compiled IR to the runtime comparison.

The xv6 suite runs JIT, dynamic and ahead-of-time compilation for both
scalar and pipelined RISC-V, plus scalar Verilator and Arcilator. Each AOT
test builds an isolated library for its CPU and checks that the library
rejects an unrelated design. The UART test requires the command's output
on its own line and a new shell prompt, so a terminal echo alone cannot pass.

Run the browser scenarios after `web:check`. They use Playwright Chromium.

```bash
(cd web && bunx playwright install chromium && bun run test:integration)
```

GPU execution is a separate opt-in check. It requires an Arcilator build
with ArcToGPU support and compatible hardware. Check the toolchain with
`bundle exec rake deps:check_gpu` before enabling `RHDL_ENABLE_ARCILATOR_GPU=1`.
