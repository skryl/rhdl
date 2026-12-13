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
loads the existing payload without invoking CIRCT.

## Import and regeneration

Use `RHDL::Codegen::CIRCT::Design.from_mlir(text, top: 'top')` for a complete
supported design. Use `RHDL::Codegen.import_circt_mlir` to inspect diagnostics
when importing a library, a partial hierarchy or declared external modules.
CIRCT verification checks the MLIR. RHDL's strict import also checks that the
operations have supported semantics for raising and execution.

A raised class can retain its original operations. Pass `core_mlir_path:`
to reuse unchanged source text, or `fresh: true` to regenerate from the
Ruby declarations. Inspect `design.source_map` to see which modules reused
text. Use the [web build guide](web_simulator.md#build-pipeline) to refresh
and verify the precompiled browser runtimes when a design changes.
