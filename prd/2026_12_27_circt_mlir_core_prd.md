# Make verified CIRCT MLIR the compiler boundary

**Status** All nine phases passed verification on 2026-12-28 at [`91437755`](https://github.com/skryl/rhdl/commit/91437755024b7c760d44ea37adfd9683014d6777).

**Branch** `codex/circt-mlir-core`

**Base** [`0fc3d6f8`](https://github.com/skryl/rhdl/commit/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646) on `master` after [#258](https://github.com/skryl/rhdl/pull/258)

**First milestone.** Compile an 8-bit clocked register from Ruby and from
independently written MLIR. Run both on the Rust interpreter with the Ruby
importer, Ruby flattener and runtime JSON disabled. Verify the selected top,
source location and output on each edge. Then reopen the compiled artifact
in a process without CIRCT. This proves the new path before migrating a CPU.

## Starting point on master

The [first transition](2026_12_12_circt_design_transition_prd.md) delivered
pinned verification, specialized hierarchies, tested imports and working native
and browser simulators. Keep those results. The remaining work is to make the
verified module sufficient to compile, simulate, inspect or raise a design.

| Path on the base commit | Coupling to remove |
| --- | --- |
| [Design](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/codegen/circt/design.rb) and [verifier](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/codegen/circt/verifier.rb) | Verification hashes the emitted bytecode. Consumers still use the paired Ruby graph, assembly or a location-stripped projection. Import builds Ruby nodes before a design can be used. |
| [Ruby simulator entry](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/sim/native/ir/simulator.rb) and [Rust reader](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/sim/native/ir/common/runtime_frontend.rs) | A `Design` defaults to compact runtime JSON. Explicit MLIR uses a second text parser and builds `serde_json::Value` before constructing `ModuleIR`. Changing the default flag alone leaves both problems. |
| [Importer](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/codegen/circt/import.rb), [raiser](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/codegen/circt/raise.rb) and [source browser](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/codegen/source/source.rb) | Module spans, file text and `Design#source_map` identify definitions and reuse. They cannot trace a lowered operation back to the source expression that produced it. |
| [Gates](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/codegen/netlist/lower.rb) and [web build](https://github.com/skryl/rhdl/blob/0fc3d6f8f55bc38dca942dc2d8e0f0afc60c1646/lib/rhdl/cli/tasks/web_generate_task.rb) | Ruby separately expands Boolean logic. Browser builds still generate flat runtime JSON for execution and AOT inputs. |

### Reproduced on the base commit

```mlir
hw.module @Reg8(in %clock : !seq.clock, in %d : i8, out q : i8) {
  %r = seq.compreg %d, %clock : i8 loc("counter.sv":7:3)
  hw.output %r : i8
}
```

- `circt-opt` verified this module and `firtool` emitted a rising-edge register.
  A small host probe using the pinned MLIR and CIRCT C APIs read both text
  and bytecode, recognized the typed clock and recovered `counter.sv:7:3`.
  `Design.from_mlir` rejected the port. The Rust interpreter, JIT and compiler
  rejected `!seq.clock` even after removing the location.
- With two independent identity modules, `Design.from_mlir` required a top.
  The raw Rust MLIR path silently ran the last root. Selecting either top in
  Ruby gave the same translation-unit fingerprint. A model key needs the top too.
- The design specs and targeted native JSON and MLIR counter examples passed
  (28 examples). They protect existing behavior while the new cases expose gaps.

## Target architecture

```text
Ruby DSL -> elaboration ---------------------------+
Verilog / SV -> circt-verilog ---------------------+
VHDL -> GHDL -> Verilog -> circt-verilog ----------+--> Verify and select top
External emitter -> HW MLIR (lower FIRRTL first) --+             |
                                                                 v
                                  Hierarchical CIRCT MLIR with locations
                                     |      |      |
      Inspect, draw, debug <---------+      |      +--> Raise editable Ruby
                                            |             -> elaborate afresh
                                            |             -> verify and compare
                               Clone for the selected backend
                                  |--> Rust plan -> interpreter / JIT / compiler
                                  |--> Arcilator -> LLVM
                                  |--> firtool -> SystemVerilog -> Verilator
                                  +--> CIRCT Synth -> gates -> optional SIMD sim

Prebuilt models -> shared simulator API -> native and web hosts
Ruby DSL -------> pure Ruby reference ---> differential tests
```

### Goals and contracts

- **Frontend contract.** A frontend supplies MLIR text or compatible bytecode,
  an optional top, source identities and any external bindings. Language-specific
  processing ends here. A JS emitter can write HW directly. A Chisel producer
  can use its own FIRRTL lowering. No Scala build or Chisel integration is required.
- **Design contract.** Keep `CIRCT::Design` as the public immutable handle.
  The authoritative value is a verified, hierarchical module in a versioned
  HW/Comb/Seq profile. Preserve symbols, types, parameters, initialized state,
  locations and external declarations. Generate typed Ruby views on demand.
  Inspection can accept an unbound library. Execution needs a resolvable top,
  bound dependencies and supported semantics.
- **Backend contract.** A registered builder declares its supported profile,
  targets and capabilities. It compiles a copy of the design with its own
  passes and returns a model plus a manifest. A runtime opens that model.
  Neither step depends on the source language. Board code owns ROMs, devices,
  display and input. A request for an unsupported feature fails explicitly.
- **Identity.** Keep the whole-unit fingerprint for provenance. Key a model
  by that digest, selected top, profile, bindings and initial images, backend
  and tool versions, target, pass options and ABI. Record port and debug
  mappings, capabilities and output hashes. Checkpoints also bind the model
  and state layout. Invalidate stale entries before execution.

A frontend can start as an external program that writes a file. Backend
registration belongs in the host. The proposed interfaces below make the
dependencies explicit. Names are illustrative.

```text
frontend.emit(inputs, options)                  -> MLIR + optional source map
compiler.verify(MLIR, top, bindings, profile)   -> Design
builder.compile(Design, target, options)        -> model + manifest
runtime.open(model, manifest)                   -> session
session.capabilities()                          -> supported operations
```

### Compatibility and non-goals

Compiling a new design still requires CIRCT `firtool-1.143.0`. Pure Ruby
simulation and loading compatible prebuilt models remain tool-free.
Keep metadata, diagnostics and manifests in JSON where useful. Retire runtime
JSON as the design exchange format. Existing saved JSON remains an explicit
compatibility input. Never reinterpret the existing explicit `:circt` format
as bytecode. This work excludes a new HDL language, a new CPU, a
browser LLVM distribution, physical implementation and a rewrite of the
execution engines.

## Phased plan and implementation checklist

Land one reviewable change at a time. Reproduce each failure, make the
smallest change that passes and refactor with the regression in place.
Check each exit only after collecting evidence.

- **First model (1–2).** Prove the host compiler and tool-free runtime.
- **Extension points (3–5).** Define simulation, import and source mapping.
  Frontend work can start after phase 1.
- **Migration (6–8).** Move existing runners and shipped models. Gate
  synthesis can proceed independently once the verified module exists.
- **Removal (9).** Delete superseded code after the migration tests pass.

### Release verification

The [full suite](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561866866)
ran on one clean checkout at `91437755`. All 6,820 examples passed in
3 hours 40 minutes with zero pending. Three workers used seed 45412.
Across 294 samples taken 45 seconds apart, available memory stayed at
or above 9,026 MiB and swap usage stayed at zero. The [test guide](../docs/circt.md#test-levels)
records the commands and timings for all three levels.

The [17 groups at `7cbac2be`](https://github.com/skryl/rhdl/actions/runs/52236624369)
passed all 6,820 examples. The reports matched [independent discovery at `91437755`](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867278)
across 648 files. No examples were missing, extra, duplicated or pending.
The comparison used the source file and example description to distinguish
430 SPARC64 and 94 AO486 cases generated from shared templates. Directory
discovery excludes seven suite loaders to avoid repeating examples.

After the Rust sampler change, the [updated SPARC64 runs](https://github.com/skryl/rhdl/actions/runs/52240996414)
passed all 37 integration examples and four profile and optimization
examples. A [clean checkout](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867246)
confirmed that the compiler source and regression on the branch were
identical to those tested. Substituting the new SPARC64, library and
remaining unscoped reports still matched the full inventory exactly.

The native checks ran on Ubuntu 24.04 x86-64 with Ruby 3.3.14, Rust
1.101.0, CIRCT `firtool-1.143.0`, GHDL 4.1.0 and Verilator 5.020.
The web build used Verilator 5.032 and Emscripten 4.0.12. Browser tests
used Bun 1.5.0 and Chromium 145.0.7632.6.

| Check | Result |
| --- | --- |
| [Library](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867250) and [native engines](https://github.com/skryl/rhdl/actions/runs/52240996414/job/161550195313) | 2,669 Ruby examples and 69 Rust tests passed. |
| [SPARC64 integration](https://github.com/skryl/rhdl/actions/runs/52240996414/job/161550195299) | All 37 examples passed, including dual-core bus transactions, guest results and raised-source checks. |
| [RISC-V](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303628) and [AO486](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303469) | All 463 and 277 examples passed, including xv6 and DOS keyboard input. |
| [Game Boy](../docs/gameboy.md#prince-of-persia-gameplay) | Five paths reached the lower chamber with matching LCD hashes at all 17 samples. |
| [Optional GPU support](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867278) | The pinned Arcilator lacks the GPU lowering option. The explicit unsupported-capability diagnostic passed. |

Both [PR jobs at `91437755`](https://github.com/skryl/rhdl/actions/runs/52244672237)
passed. The compiler job ran 176 focused examples and four Rust plan tests.
The main job passed 6,260 non-slow examples on four workers, including
the cold AO486 build. It also passed 69 Rust tests, 534 short web tests
and 18 Chromium checks against the production bundle.

The [replay check](https://github.com/skryl/rhdl/actions/runs/52226813368/job/161505226866)
verified explicit RSpec seeds on a single process and across parallel
workers. The PR job sets `RHDL_FAIL_ON_PENDING=1` so that a missing
backend cannot leave the non-slow suite green with skipped examples.
Local development can still run a subset with optional tools missing.

### Implementation milestones

<details>
<summary>Compiler, runner, distribution and benchmark evidence by milestone</summary>

[Run 52165005138](https://github.com/skryl/rhdl/actions/runs/52165005138)
at `bd7a318b` passed 49 host and installer examples plus four interpreter
plan examples. [Run 52165335808](https://github.com/skryl/rhdl/actions/runs/52165335808)
at `d826bfe9` then passed 50 host examples, both malformed-input Rust
tests, four plan examples and the standalone Ruby oracle.

The [five-backend comparison](https://github.com/skryl/rhdl/actions/runs/52165687635)
at `c34a893d` passed the 514-sample oracle on the Rust interpreter, JIT,
compiler, Arcilator and Verilator. Rust passed 18, 20 and 23 unit tests.
The first broader native run found 66 failures across 233 examples, chiefly
missing array and memory handling. The next native run covered the fixes.

[Run 52166516289](https://github.com/skryl/rhdl/actions/runs/52166516289)
at `45861d8b` passed all five frontend checks, including the 9-bit adder
on the interpreter and Verilator, independent inspection and raising failure.

The same revision then passed the full 233-example native selection, all
61 Rust unit tests, TypeScript and 524 short web tests. The freshness check
rejected the old simulator binaries, as required after changing the loader.

[Run 52167384366](https://github.com/skryl/rhdl/actions/runs/52167384366)
at `ffcfd108` passed 53 host and origin checks plus the clean Ruby rebuild.
The generated and edited Ruby sources ran in separate processes, with each
model manifest matching the freshly emitted MLIR digest.

[Run 52170425180](https://github.com/skryl/rhdl/actions/runs/52170425180)
passed the 120 gate and lane examples, including the Apple II diagnostic.
The native Game Boy model matched 17 LCD checkpoints. The earlier staged
and handwritten runs also matched all 17. The first library regression
found feedback and latch issues. [Run 52171529106](https://github.com/skryl/rhdl/actions/runs/52171529106)
passed all 2,428 medium library examples, 24 CPU and Game Boy runner
examples, TypeScript and 527 fast web tests.

[Run 52169297410](https://github.com/skryl/rhdl/actions/runs/52169297410)
passed 11 AO486 runtime checks including DOS keyboard input. After removing
the Rust assembly parser, all three engine suites passed (16, 21 and 18).
The ten Apple II simulator mode checks passed after binding private probes
to storage, including the reset vector before combinational evaluation.

[Run 52176681843](https://github.com/skryl/rhdl/actions/runs/52176681843)
passed 2,445 library examples, all 11 AO486 runtime checks and the native
Game Boy replay through 17 screens. [Run 52178223404](https://github.com/skryl/rhdl/actions/runs/52178223404)
passed 30 RISC-V tests including six new high reset vector and PC write
checks. It also executed the compiler guide with a custom frontend,
a custom backend and a tool-free model reload.

[Run 52179088023](https://github.com/skryl/rhdl/actions/runs/52179088023)
again passed all 120 gate and lane checks after the public import change.
[Run 52179474225](https://github.com/skryl/rhdl/actions/runs/52179474225)
verified the 490-module S1 hierarchy and regenerated it from Ruby.
The eight-stage conditional write regression now produces eight ports.
Expanding the shared update tree had produced 255. S1's parse and import
step went from over 330 seconds to 4.24 seconds.

[Run 52182236252](https://github.com/skryl/rhdl/actions/runs/52182236252)
at `76135323` passed 110 frontend, CLI and tool tests and 19 focused
boundary checks. The S1 import accepted all 490 typed module definitions
and regenerated 490 modules from Ruby. This run used the same native LLHD
normalization for direct import, CLI raising and ARC preparation. The
timing tests cover falling-edge writes, selective asynchronous reset,
dual-edge input sampling and incomplete sensitivity lists.

The [staged, direct, handwritten and native replays](https://github.com/skryl/rhdl/actions/runs/52180198168)
and the [fresh Ruby replay](https://github.com/skryl/rhdl/actions/runs/52180198168/job/161355556773)
produced identical LCD digests at all 17 checkpoints. The comparison
covers reset, menu navigation, crouching, running, pause and resume, and
falling through the loose floor. The imported board reached the lower
chamber at 808,658,176 system clocks. Both handwritten runs reached it
at 101,082,272 dots. Only the LCD values are compared across boards.

[Run 52184388725](https://github.com/skryl/rhdl/actions/runs/52184388725/job/161369131952)
checked the SR latch after canonicalization and a fresh round trip.
[Run 52184505048](https://github.com/skryl/rhdl/actions/runs/52184505048/job/161369508651)
matched 65,536 observations of the AO486 RAM models against the preceding
implementation. This included asynchronous pulses, address stalls, independent
clocks and masked writes. [Run 52184860724](https://github.com/skryl/rhdl/actions/runs/52184860724)
passed 22 AO486 import and memory tests plus the narrow-loop and event
regressions. The tree importer raised 72 definitions with strategy fallback
disabled. The [library checks](https://github.com/skryl/rhdl/actions/runs/52185250481/job/161371931234)
covered partial output for an absent top and verified that an external
allowlist cannot suppress an unrelated width error.

[Run 52185576741](https://github.com/skryl/rhdl/actions/runs/52185576741/job/161372950700)
passed 2,593 full library examples. [Run 52186852853](https://github.com/skryl/rhdl/actions/runs/52186852853/job/161377125689)
passed 20 JIT unit tests and ten RISC-V vectors. The first 16,384 xv6
cycles ran at 91,412 cycles per second on the single-cycle CPU and 96,641
on the pipeline. The earlier implementation ran the same samples at 1,602
and 1,421 cycles per second. The JIT now counts shared expressions once
within a combinational evaluation and invalidates values after writes.

The [SPARC64 wiring checks](https://github.com/skryl/rhdl/actions/runs/52187373226/job/161378795677)
follow instance operands and results after temporary wires are inlined.
[Run 52187876444](https://github.com/skryl/rhdl/actions/runs/52187876444/job/161380412652)
passed 78 checks including the Game Boy Arcilator trace and a saved
speed controller referenced by the board wrapper. The wrapper binds
interfaces from the verified translation unit before selecting its own
dependencies.

The [JIT shell runs](https://github.com/skryl/rhdl/actions/runs/52186852853/job/161377126020)
booted xv6 on both CPU variants, executed an echo command over UART and
returned to the prompt in 12 minutes 44 seconds total. The
[raised dual-core SPARC64 test](https://github.com/skryl/rhdl/actions/runs/52187876444/job/161380412278)
matched the staged Verilator bus transactions and both cores returned 1,027.

The [Apple II FIRRTL check](https://github.com/skryl/rhdl/actions/runs/52188967670/job/161383898550)
reduced the CPU6502 representation from 3,425,649 bytes and 64,059 muxes
to 28,996 bytes and 375 muxes by naming shared expressions. The measured
firtool step went from 28.92 seconds to 0.08 seconds. The
[full library run](https://github.com/skryl/rhdl/actions/runs/52188967670/job/161383898942)
passed 2,599 examples. The [projection checks](https://github.com/skryl/rhdl/actions/runs/52189904392/job/161386917807)
passed 183 examples after the compatibility flattener switched to the
verified hierarchy.

The [AO486 round trip](https://github.com/skryl/rhdl/actions/runs/52190638365/job/161389281159)
matched all 72 modules after generating fresh MLIR from raised Ruby. The
comparison traces each output, state update, memory write and child input
through named probes. Swapping same-width ports or changing an operand
produces a mismatch.

The [SPARC64 import suite](https://github.com/skryl/rhdl/actions/runs/52189500045/job/161385621006)
passed 508 examples. It lowers each requested cell and its dependencies.
Changing a second requested root is detected even when the first still
matches. The [AO486 import suite](https://github.com/skryl/rhdl/actions/runs/52190880423/job/161390072573)
passed 168 examples including 128 clocks of cache initialization, reset
during initialization and a one-cycle CPU request. It ran the same
stimulus on the imported module, the in-memory projection and fresh MLIR
from Ruby.

The [updated library checks](https://github.com/skryl/rhdl/actions/runs/52192194857/job/161394307236)
passed 2,604 examples including the AO486 internal clock probe. The
[importer tests](https://github.com/skryl/rhdl/actions/runs/52194388546/job/161401317592)
passed 174 examples. Two builds from the same VHDL and SystemVerilog
inputs produced identical fingerprints. The source map resolved both
original input lines. The direct import and MLIR freshly generated from
raised Ruby passed all 256 pairs of four-bit inputs.

The [handwritten Game Boy comparison](https://github.com/skryl/rhdl/actions/runs/52198930148/job/161415969488)
ran through 100 displayed frames in 16 minutes 36 seconds. The Rust
interpreter, JIT, compiler and Verilator matched CPU registers, VSync counts
and every LCD pixel at six observation points. Before the fix, two tied-off 129-bit probes
forced every expression onto the multiword evaluator. The scalar engines
now retain every bit of a constant probe and still use full-width evaluation
when a calculation reads that probe.

[Arcilator and Verilator startup](https://github.com/skryl/rhdl/actions/runs/52201040693/job/161422646476)
passed four power-on, capture and reset checks, followed by 68 tooling
and runner tests. The Arcilator adapter uses the initial function named
in the generated layout. A typed rewrite packs initialized array registers
on its private copy, preserving source locations, reset operands and
register attributes.

[Two failing regressions](https://github.com/skryl/rhdl/actions/runs/52202587064/job/161427613651)
reproduced a stale Apple II library and a missing Game Boy timing probe
that was silently read as zero. The [board tests](https://github.com/skryl/rhdl/actions/runs/52203349914/job/161430019680)
now check source bytes, headers, flags, tool versions, simultaneous
builders, replaced binaries and mismatched state layouts. The MOS 6502
verified two different programs against the same Verilator build. The
first startup took 13.47 seconds and the second took 0.21 seconds.

[External frontend tests](https://github.com/skryl/rhdl/actions/runs/52204030615/job/161432249127)
reject a cached design with a different top. The source map keys operations
to the verified bytecode and input file digests. An external name survives
reopening the bytecode and expires after the source file changes. The
[installed gem](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867162)
ran the dependency-free reference on Ruby 3.1.7 and
[3.3.14](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867283)
outside the checkout. Both versions preserved the bytecode source map,
produced the same compiled model ID and reloaded the plan with an empty
executable search path.

The [mixed HDL import](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303410)
and [fresh compile of 76 Ruby files](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303390)
logged MLIR digests of `7f79b2c9` for the imported core and `4986bbdf`
for the regenerated hierarchy. The raised run isolated the Ruby files
before elaboration. The clocks, frames, scanlines, program counters and LCD
hashes in both logs agreed at all 17 samples with the [staged reference](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303413).
The last sample was clock 808,658,176, frame
1,422, PC `$3330`. The [handwritten](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303320)
and [native](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303424) designs
matched all 17 LCD hashes using their own dot clock. Their last sample
was dot 101,082,272, frame 1,424, PC `$3334`. The
[separate runtime comparison](https://github.com/skryl/rhdl/actions/runs/52236624369/job/161536303043)
matched CPU timing, bus pins and video on staged and normalized Verilator,
staged and saved-core Arcilator and compiled Rust. It samples every
128 clocks through clock 16,384, then checks the state and video at
clock 4,000,000.

An [AO486 cache test](https://github.com/skryl/rhdl/actions/runs/52213172156/job/161461575166)
starts both BIOS probes in one process, starts them again in a second
process and checks that neither backend rewrote its build receipt. Cold
startup took 267.03 seconds and reuse took 7.34 seconds. Arcilator
compiles and hashes the same private MLIR copy with process-specific
source paths removed. The original file retains locations for raising.

A [cold parallel build](https://github.com/skryl/rhdl/actions/runs/52219773601/job/161482812904)
exceeded the headless example's 360-second limit. A
[four-worker replay](https://github.com/skryl/rhdl/actions/runs/52224307847/job/161497267433)
showed one compilation shared by both Arcilator cases. A
[compiler profile](https://github.com/skryl/rhdl/actions/runs/52224307847/job/161497267620)
attributed 200 of Clang's 287 seconds to the first DAG combine pass.
On the [same Intel Xeon 6973P-C runner](https://github.com/skryl/rhdl/actions/runs/52227219352/job/161506529386),
Clang 18.1.3 optimizing the IR and LLVM 23 `llc` generating the object
took 89.14 seconds for the model build. Clang alone took 245.14 seconds.
The median time for 200,000 cycles across three repeats improved from
6.316 to 6.126 seconds. All six runs matched the 42 register and display
observations. The runner records both tool versions in the build receipt.

The [parallel regression](https://github.com/skryl/rhdl/actions/runs/52228563264/job/161510823245)
at `333013ac` ran four workers on an AMD EPYC 7763 with seed 45412.
The headless case took 118.86 seconds and the BIOS case 119.18 seconds.
They shared one build, and a fresh process ran the headless case in
7.69 seconds without changing the receipt. The timeouts stayed at 360
and 420 seconds. The [unoptimized comparison](https://github.com/skryl/rhdl/actions/runs/52226813368/job/161505226509)
showed why preserving optimization matters. On its Intel Xeon runner,
a DOS boot and `VER` command took 435 seconds at `-O0` and 301 seconds
at `-O2` with the library already built.

The [parallel SPARC64 run](https://github.com/skryl/rhdl/actions/runs/52235527958/job/161532849983)
exposed a large register sampler. On a single design, the
[compiler change](https://github.com/skryl/rhdl/commit/12a64243f73ab71063e6a388f89a734cbfe66d22)
reduced peak `rustc` memory from 14.78 GiB to 1.05 GiB. The
[paired test](../docs/performance.md#compiling-large-register-banks)
compared all signals, bus transactions and final state over 4,096 clocks.
The [complete optimization matrix](https://github.com/skryl/rhdl/actions/runs/52240996414/job/161550195351)
used fresh MLIR from raised Ruby in all four variants. Three cold Rust
compiler invocations each produced 28 sampling functions. The largest
peak was 1.27 GiB. Arcilator and the Rust compiler passed all four variants.

The [buffer lifetime tests](../docs/performance.md#native-trace-buffers)
also reproduced a leak in the native simulation wrappers. After the
[cleanup](https://github.com/skryl/rhdl/commit/1e75dbc3c92ab5edabbc60726744fcbf0c3ad3a8),
128 repeated one-MiB trace reads grew resident memory by 2 MiB on Ruby 3.3.
The tests check release on success, early return and an exception.

The [shared signal tests](https://github.com/skryl/rhdl/actions/runs/52215583436/job/161469306525)
reproduce collisions between ports, wires, nested instances, sibling
registers and generated clock names. They verify the resulting connections
in the native plan, optional Synth netlist, source map and schematic.
The same run checked all 1,024 indices of a ten-level array selector.
The [Rust tests](https://github.com/skryl/rhdl/actions/runs/52217020642/job/161473906390)
reject duplicate physical signal names while keeping memory names in a
separate namespace.

The [clean build at `ff604f1a`](https://github.com/skryl/rhdl/actions/runs/52217020642/job/161473905959)
rebuilt all 12 simulators. Each of the three Game Boy backends restored
the title, menu and Level 1 states and matched 1,024 additional dots per
scene. The [distribution refresh](https://github.com/skryl/rhdl/commit/a736e380abae5ce68c65491caebac7239c22ead8)
changed six Rust binaries, both generated preset lists, the stamp and
the three checkpoint files. The six Arcilator and Verilator binaries
were byte-identical. A [clean checkout](https://github.com/skryl/rhdl/actions/runs/52219256252/job/161481038852)
matched all 18 object hashes and file modes.

The [follow-up rebuild](https://github.com/skryl/rhdl/actions/runs/52226126084/job/161503043640)
reproduced all twelve binaries, three checkpoint sets and two preset
lists byte for byte. The [new build stamp](https://github.com/skryl/rhdl/commit/f71882d98902ab6f8646f6ffc961a75ba11a9248)
also records the native host sources used after the verified hierarchy
is exported. Editing only `arc_presets.h` and backdating the file made
`web:verify` fail. Restoring the header made it pass. The PR job checks
that both preset files are tracked and match a fresh export.

The [final compiler build](https://github.com/skryl/rhdl/actions/runs/52240996414/job/161550194971)
regenerated the 12 simulators with the new register sampler. Five Rust
compiler binaries changed. The other seven and all three Game Boy checkpoint
sets reproduced byte for byte. The [refresh](https://github.com/skryl/rhdl/commit/d9dd5b186e08cf5a5405b0ac024ea1c374fc0ad4)
includes the five binaries, the new stamp and both preset lists. A
[clean checkout](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867246)
matched all 18 hashes and modes and the exact generator source used to
compile them.

[Chromium 145.0.7632.6](https://github.com/skryl/rhdl/actions/runs/52217020642/job/161480655174)
displayed all 600 consecutive frames from the scheduled Game Boy
Verilator worker in 10.033 seconds, or 59.80 FPS with tracing off.
The 95th percentile display interval was 16.725 ms. In the unpaced
comparison, the frame number, PC, guest input byte and LCD hash agreed
at all 601 samples including the start. Scheduled Verilator delivered
180.55 FPS, plain Verilator 14.59 and Arcilator 6.67. The separate
six-tab trials with tracing enabled and disabled measured 59.80–59.81 FPS
on an AMD EPYC 9V45. The shorter Level 1 test matched four observations
across the Rust compiler, Arcilator and Verilator.

The [clean production Chromium run](https://github.com/skryl/rhdl/actions/runs/52219256252/job/161481038647)
first proved that removing the CPU program, MOS 6502 snapshot or xv6
kernel fails the corresponding boot test. After restoring the files,
all 565 tests across 126 files passed, including the Ruby terminal
and the xv6 shell boots. The browser server could only serve files from
`web/dist`. The [rebuild with the new register sampler](https://github.com/skryl/rhdl/actions/runs/52240996414/job/161557801160)
passed the same 565 tests in 11 minutes 28 seconds. All three Game Boy
backends matched the same four samples for PC, frame number and LCD hash.

The [Electrobun 1.18.1 Linux build](https://github.com/skryl/rhdl/actions/runs/52244667951/job/161561867381)
matched the production site byte for byte. It opened the packaged app
under Xvfb, selected the Game Boy runner and verified all four LCD shades.
After deliberately corrupting a startup program, the prebuild hook
repaired it with a production build. The [earlier fault tests](https://github.com/skryl/rhdl/actions/runs/52204910470/job/161435059990)
also covered a stale RISC-V Linux descriptor, swapped Game Boy checkpoints,
a missing worker and a missing Ruby terminal binary.

The [paired measurements](../docs/performance.md#comparing-a-saved-execution-plan-with-the-previous-release)
record simulator input size, cold and warm compilation, native execution
and process memory. The [separate host profile](https://github.com/skryl/rhdl/actions/runs/52219256252/job/161481038862)
counts source locations and includes persisted manifests in the size
comparison.

</details>

### 1. Read one verified module

- **Red.** Add the register above, its `i1` plus `seq.to_clock` equivalent
  and two independent roots to [design specs](../spec/rhdl/codegen/circt/design_spec.rb).
  Exercise text, bytecode, a selected child, aliases, a missing top and bad tool versions.
- **Green.** Give the host compiler a single binding to the pinned MLIR and
  CIRCT C APIs. Use it to parse, verify, walk and clone operations for
  Ruby inspection and Rust plan generation. Resolve symbols and the reachable hierarchy
  once. Inventory supported operations, attributes, types and two-state
  semantics in a versioned profile. Keep source assembly for display. Retain
  verified bytecode for reuse and preserve the original location graph.
  Teach [dependency installation](../lib/rhdl/cli/tasks/deps_task.rb) to check
  matching libraries and headers and build the host executables. Load
  compiler dependencies only on compilation.
- [x] **Exit.** Both formats expose the same typed ports and locations. Ambiguous
  roots fail consistently unless selected. Two selections cannot reuse each
  other's model. Compiling in either order leaves the original module unchanged.

### 2. Run the first register without runtime JSON

- **Red.** In [native input tests](../spec/rhdl/sim/native/ir/ir_simulator_input_format_spec.rb),
  fail the new case if it calls `Import.from_mlir`, `Design#flat`,
  `RuntimeJSON` or the Rust text reader. Drive `d` through 0, 250, 4 and 255. Verify
  capture on rising edges and stability between them.
- **Green.** Walk typed operations into the existing [Rust model](../lib/rhdl/sim/native/ir/common/runtime_model.rs)
  and its scheduler. Start with ports, constants, wires and registers.
  Map typed clocks to physical pins inside the adapter. Separate host lowering
  from the runtime crate. Give the interpreter a bounded, versioned binary
  plan loader with explicit byte lengths. Keep this plan private to the Rust backends.
- [x] **Exit.** The Ruby and independent MLIR versions pass in memory and after
  reload without CIRCT. Reject malformed sizes, unknown versions and mismatched
  model IDs. This route bypasses both handwritten MLIR parsers and all
  runtime JSON conversion. The model manifest carries metadata.

### 3. Make simulator selection independent of the test

- **Red.** Run the same accumulator stimulus against Rust, Arcilator and
  Verilator. Require a custom test backend to register without editing any
  frontend or board. Reject unsupported trace and checkpoint requests.
- **Green.** Extend the [native ABI](../lib/rhdl/sim/native/abi.rb) and the
  existing [Arcilator](../lib/rhdl/sim/native/mlir/arcilator/runtime.rb) and
  [Verilator](../lib/rhdl/sim/native/verilog/verilator/runtime.rb) loaders.
  Register builders by name. The Arcilator builder runs ARC and LLVM passes.
  The Verilator builder calls `firtool` and compiles C++. Add Rust lowering for
  addition, mux and reset to run the accumulator. Share a session with named
  `poke`, `peek`, `expect`, `evaluate`, `step`, reset and guaranteed cleanup.
  Specify drive, settle, sample, commit and settle order, explicit clock edges,
  simultaneous edges and reset polarity. Discover memory, traces, breakpoints,
  internal probes and save/restore through capabilities.
- [x] **Exit.** One stimulus checks reset, wraparound and hold across the engines.
  Failures name the backend, cycle, clock, signal, expected and actual values.
  No implicit backend change. Switching build order or closing one session
  cannot change another session.

### 4. Open the frontend boundary and separate import from raising

- **Red.** Feed a tiny JS-generated adder and a real HDL fixture through
  the public compiler with the Ruby raiser disabled. Add a valid operation
  supported by an exporter but unsupported by the raiser. Reject an unbound
  black box for execution while allowing inspection.
- **Green.** Route Ruby elaboration, direct MLIR, Verilog/SystemVerilog via
  `circt-verilog` and mixed VHDL via GHDL staging through the same design
  constructor. Move required LLHD, SV and memory normalization into explicit
  frontend passes. Carry input locations through every pass. Keep [import reports](../lib/rhdl/cli/tasks/import_task.rb),
  staged sources, patch provenance and diagnostics. Distinguish invalid MLIR,
  unsupported frontend constructs, backend limitations and raising errors.
- [x] **Exit.** Generate the same 8-bit adder from Ruby and JS, then check the
  9-bit sums 0, 301 and 510 for (0, 0), (200, 101) and (255, 255) on at
  least two real backends. Direct import needs no generated Ruby files. A
  raising failure leaves a usable verified design intact and installs no
  partial classes.

### 5. Recover editable Ruby with source maps

- **Red.** Test nested modules, repeated instances, a named mux, register
  enable and memory read. Include absent, stale and conflicting hints, plus
  two source expressions merged by optimization.
- **Green.** Capture source spans before normalization. Carry MLIR locations
  and a versioned map of file digests, instance paths, symbols, operation
  identities and optional DSL grouping hints. Preserve multiple origins through
  flattening and optimization. Keep `Design#source_map` reuse flags compatible.
  Let the raiser recover structure only when operands, widths, priority and
  clock semantics agree. Otherwise emit equivalent low-level DSL or a diagnostic
  naming the unsupported operation and its source. Never evaluate source snippets from a map.
- [x] **Exit.** A debugger signal resolves to its originating expression when
  available. Hints improve named structure without changing behavior. Rebuild
  in a clean process containing only generated Ruby and its dependencies,
  with `fresh: true`. Record the digest of the regenerated MLIR actually
  supplied to each lowering. An edit to the Ruby changes the observed result.

### 6. Migrate native engines and board runners

- **Red.** Extend [design parity](../spec/rhdl/codegen/circt/design_parity_spec.rb)
  and [memory parity](../spec/rhdl/codegen/circt/memory_parity_spec.rb) to
  catch lost defaults, signed operations, values wider than 64 bits, multiple
  clocks, asynchronous reset pulses, synchronous old-word reads and disabled ports.
  Require explicit diagnostics for unsupported masks, unknowns and latencies.
- **Green.** Finish typed lowering for the supported operation inventory.
  Round-trip the verified module without the elaboration graph. Encode any
  lost hardware semantics in MLIR before switching a consumer. Derive the
  [schematic](../lib/rhdl/codegen/schematic/schematic.rb) and symbol tables
  from that same hierarchy.
  Reuse the plan for the Rust interpreter, Cranelift JIT and compiled models.
  Migrate [AOT generation](../lib/rhdl/sim/native/ir/ir_compiler/src/bin/aot_codegen.rs),
  exports, benchmarks, 8-bit CPU, MOS 6502 and Apple II first. Follow with
  RISC-V and Game Boy, then AO486 and SPARC64. Replace per-runner JSON caches
  and pass lists with manifest-backed builds. Preserve board-specific bus
  timing, devices, external memory, parallel execution and debug pin names.
- [x] **Exit.** Each migrated runner passes independent vectors or a reference
  trace with old readers disabled. Compare staged HDL, direct import, freshly
  raised Ruby and handwritten designs wherever available. Distinguish the
  paths in logs even when their output bytes match.

### 7. Move gate synthesis behind an optional backend

- **Red.** Guard [gate compilation](../spec/rhdl/codegen/netlist_design_spec.rb)
  against the old Boolean expander. Test wired instances, hierarchy, bus order,
  resets, enables, latches, initialized memories and single versus parallel lanes.
- **Green.** Lower a private module copy with CIRCT Synth. On the pinned build,
  `--convert-comb-to-synth --synth-lower-word-to-bits --synth-lower-variadic --synth-structural-hash`
  turned a registered 4-bit adder into `synth.aig.and_inv`, wiring operations
  and a remaining `seq.compreg`. Map those results to gate connectivity, state
  and the existing lane scheduler. Check remaining state and memory forms
  explicitly. Evaluate a separate RTL-to-Yosys adapter only for demonstrated
  gaps. Never route ordinary RTL simulation through gates.
- [x] **Exit.** Preserve `Sim.gate_level`, gate export, saved netlist loading and
  [state parity](../spec/rhdl/sim/native/netlist/state_parity_spec.rb). Remove
  duplicated synthesis rules only when the supported catalog and the
  [Apple II diagnostic](../spec/examples/apple2/integration/apple2_deadtest_spec.rb) pass. An uncovered primitive keeps this phase open.

### 8. Ship the same artifacts to web and desktop

- **Red.** Block runtime JSON generation during preset builds. Reject
  swapped WASM files, wrong model IDs, old checkpoints and missing workers.
- **Green.** Build plans and AOT models on the host. Feed the checked-in
  Rust, Arcilator and Verilator WASM outputs through the existing worker
  protocol. Generate [backend availability](../web/app/components/sim/runtime/backend_defs.ts)
  from manifests. Let the generic runner load a saved plan or compatible
  JSON. Keep hierarchy, source and schematic data separate from
  execution. Rebuild affected binaries, checkpoints and the build stamp together.
- [x] **Exit.** `bundle exec rake web:check` verifies fresh inputs and shipped
  bytes. Chromium loads and steps all 20 packaged backend combinations
  across six presets and 12 simulator binaries. It also exercises the
  generic interpreter, for a total of 21 combinations. Check display, keyboard, touch,
  traces, restore and hidden tabs. Preserve scheduled Verilator as the Game
  Boy default with Prince of Persia at the New Game menu. Compare 600 LCD
  intervals on the same host with tracing off, then measure tracing separately.

### 9. Retire alternate paths and verify the release

- **Red.** Add CI guards that fail on compiler use of the former Ruby or
  Rust assembly readers, runtime JSON normalization, or independent Ruby gate
  synthesis. Include a cold build with empty caches and a tool-free reload.
- **Green.** Delete obsolete readers, projection workarounds and redundant
  dispatch after parity. Isolate legacy payload decoding and any promised
  explicit JSON export from normal builds. Keep public typed views derived
  from MLIR. Update the migration table, CLI help, examples, architecture
  docs and source-map format. Publish one minimal frontend and backend example.
- [x] **Exit.** The only remaining legacy paths have [named compatibility tests](../docs/circt.md#legacy-payloads).
  A clean checkout reproduces the models and all release gates below pass.
  Record tool versions, results, performance, unsupported capabilities and
  the tested commit before requesting merge approval.

## Test levels and acceptance criteria

Use the [smallest applicable level](../docs/circt.md#test-levels).
Start with a single failing example. Broaden coverage only when needed.
Reproduce the 28-example baseline on `0fc3d6f8` with the pinned tools and
native libraries installed.

```sh
bundle exec rspec spec/rhdl/codegen/circt/design_spec.rb \
  spec/rhdl/sim/native/ir/ir_simulator_input_format_spec.rb:494 \
  spec/rhdl/sim/native/ir/ir_simulator_input_format_spec.rb:536
```

| When | Evidence required |
| --- | --- |
| Short, per change | Focused profile, input, API, source-map and diagnostic examples. Place fast new files in [the short selection](../spec/support/spec_levels.rb). Run the affected Bun test for a worker change. |
| Med, per migrated boundary | Scoped integration tests such as `bundle exec rake 'pspec:med[lib]'`, affected locked Rust crate tests and the relevant native or Chromium comparisons. |
| Full, before final cutover | Run `bundle exec rake pspec:full` for the cross-system change, the [CI checks](../docs/circt.md#continuous-integration) and `bun run test:full` in `web/`. Keep hardware-dependent GPU results separate. |

Completion also requires these independent observations.

- [Game Boy](../spec/examples/gameboy/import/gameplay_spec.rb) matches all 17
  LCD checkpoints through the lower chamber. Keep staged, raised, handwritten
  and native runs. Add a distinct direct-import comparison.
- [SPARC64](../spec/examples/sparc64/integration/multicore_spec.rb) matches
  acknowledged Wishbone transfers and both cores compute 1,027. Verify
  [raised source provenance](../spec/examples/sparc64/integration/raised_source_spec.rb)
  independently. [AO486](../spec/examples/ao486/integration/hdl_runtime_spec.rb)
  retains DOS boot and input coverage. [RISC-V](../spec/examples/riscv/xv6_shell_io_spec.rb)
  produces guest output followed by a new prompt.
- An independently registered emitter and test backend work together without
  edits to the core dispatcher. Direct simulation passes with raising
  disabled. Raised-source tests pass with source reuse disabled. Loading
  saved models requires no compiler libraries in the runtime process.

## Risks and rollout

- **Semantic drift.** Preserve hierarchy, instance bindings and locations
  before optimization. Compare fixed inputs at matching edges. Report the
  first differing cycle, signal, source and lowering path.
- **Deployment cost.** Check native library versions and architecture at
  compilation. Exercise missing and incompatible installations. Keep native
  compiler dependencies out of runtime packages and WASM.
- **Time and memory.** Measure cold and warm compilation, peak memory, artifact
  size and throughput against the base on the same machine. Investigate
  regressions above 10% using the [existing baseline method](2026_12_12_circt_design_transition_prd.md#cost-of-verification-and-execution).
- **Rollback.** Migrate one consumer at a time with separate cache namespaces.
  If parity fails, retain the previous release for that consumer and fix the
  failing case. Roll back the model, manifest and checkpoints together.
  Never mask a failed new build by silently executing a cached older model.
