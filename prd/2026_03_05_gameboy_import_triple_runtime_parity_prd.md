# Game Boy runtime parity across the CIRCT import pipeline

## Status

Completed 2026-12-27

## Context

The original parity harness normalized short traces from three backends.
Subsequent source selection work made staged Verilog the default for both
Verilator and Arcilator. A staged run alone no longer established that the
saved CIRCT core could execute. A direct run of the bare `gb` module also
lacked the CPU probes and boot ROM interface of the `Gameboy` system.

The gate now exercises five paths from a single strict, unstubbed import.

| Engine | Inputs |
| --- | --- |
| Verilator | Staged source and normalized firtool output |
| Arcilator | Staged source and the saved `gb.core.mlir` with the imported wrapper |
| Native compiler | Raised Game Boy hierarchy compiled through the verified CIRCT design |

The Verilator-only gate also compares regenerated RHDL output. It copies
the generated Ruby files to a clean directory and forces RHDL source
selection. A stale Verilog file or runtime payload cannot satisfy that
comparison. All captures use the public runners. A compile failure in an enabled gate
fails the test. Missing prerequisites and the opt-in switch have explicit
skip reasons.

## Goals
1. Add a deterministic runtime parity spec for Game Boy import under `spec/examples/gameboy/import`.
2. Compare PC/opcode progression between Verilator (staged pure Verilog) and the IR runtime leg. The current backend is `:compiler`.
3. Add Arcilator consumption of the CIRCT step and enforce 3-way parity when the CIRCT artifact is Arcilator-legal.
4. Keep Arcilator on the imported CIRCT artifact path (`imported gb.core.mlir -> hwseq -> ARC`) so it is comparing the same imported design leg as the IR compiler backend.
5. Keep failure diagnostics actionable (which stage failed, command excerpt, first mismatching events).

## Non-Goals
1. Changing the default runtime source selection.
2. Fixing all upstream CIRCT/Arcilator legality issues in this PRD if discovered.
3. Replacing existing Game Boy behavioral specs.

## Phased Plan (Red/Green)

### Phase 1: Red - 3-Way Runtime Parity Spec Scaffold
Red:
1. Add a new slow spec file for runtime parity with explicit toolchain gating.
2. Add failing expectations for Verilator-vs-IR progression parity and 3-way parity shape.

Green:
1. Wire importer invocation and deterministic ROM fixture generation.
2. Wire common trace normalization + comparison helpers.

Exit Criteria:
1. Spec scaffold runs and exercises importer + runtime harness setup path.

### Phase 2: Green - Verilator(Pure Verilog) vs IR Compiler(Raised RHDL)
Red:
1. Detect array-select legalization errors, unintended source substitution and diverging CPU traces.

Green:
1. Import the staged sources with pinned CIRCT and retain the normalized firtool output separately.
2. Run Verilator on both artifacts with the same boot ROM and cartridge.
3. Compile the raised hierarchy with the native `:compiler` backend.
4. Compare sampled CPU state, final cycle count and video output across all runs.

Exit Criteria:
1. Verilator-vs-IR progression parity assertion is green.

### Phase 3: Green - Arcilator(CIRCT) Integration
Red:
1. Attempt direct Arcilator consumption of imported CIRCT MLIR and capture legalization failures.
2. Verify that at least one Arcilator run uses the imported CIRCT source directly.

Green:
1. Bind the board wrapper to the original `gb.core.mlir` modules, verify the assembly, then lower it to ARC.
2. When Arcilator compile succeeds, assert strict parity against Verilator/IR traces.
3. When Arcilator compile fails due known ARC legality issues, surface explicit diagnostics with failure reason and command excerpt.

Exit Criteria:
1. The enabled spec compares all three engines. A mismatch identifies the two captures and their first difference.

### Phase 4: Regression and Workflow
Red:
1. Ensure spec is included in the slow Game Boy import suite.

Green:
1. Run targeted spec file.
2. Run broader `spec/examples/gameboy/import` suite with `INCLUDE_SLOW_TESTS=1`.

Exit Criteria:
1. New test path is stable and documented through spec naming/location.

## Acceptance Criteria
1. New runtime parity spec exists under `spec/examples/gameboy/import`.
2. Verilator consumes staged pure Verilog artifact (not raised RHDL Verilog export).
3. IR runtime consumes the imported design runtime path. The current backend is `:compiler`.
4. Arcilator path is attempted on imported-CIRCT-lowered ARC artifact and participates in parity when legal.
5. Failures/pending states include actionable stage-specific diagnostics.

## Risks and mitigations

- A pair of empty or truncated traces can agree. Require the requested
  sample count and the final cycle count on every path.
- The LCD is still blank during part of boot. In addition to comparing
  the frame hash, run a short independent boot program that draws
  alternating shades 2 and 3 on every row.
- A regenerated hierarchy can conceal a source-selection mistake. Verify
  the wrapper against the saved module signatures, retain the imported
  bodies, and make the source choice explicit in the parity helper.

## Verification

The bare core lacked `gb_core_cpu_ir`. Three new routing and binding
tests failed before the change. The wrapper now keeps all 75 imported
module bodies. The 29 targeted tests passed. A direct four-million-cycle
comparison of the wrapped core with staged Verilator matched 128 boot
samples, the final CPU state and all fields of the final video snapshot.
Both reported three completed frames.

The board can also have a separate imported speed controller. A regression
showed that the wrapper only received the CPU module. It now takes its
interfaces from the complete verified design. A missing dependency raises
an error. A same-size edit with the timestamp restored previously reused
a stale wrapper. The cache now tracks file content. All 86 focused checks
passed. A separate 1.2-million-cycle LCD run on each of the saved core and
the native compiler completed two frames. Both final images matched the
expected shades at all 23,040 pixels.

A location alias caused the wrapped design to fail verification because
the alias was defined outside the hardware modules. The wrapper now
shares the original symbol table. All 465 CIRCT and code generation
checks passed. Removing only the generated wrapper from the ARC input
recovered the full 1,100,899-byte source file, including all 75 modules.

At `e44670f7` the five runners completed four million cycles each.
Both Verilator sources, staged and saved-core Arcilator, and the native
compiler agreed in all ten pairwise comparisons. Each comparison checked
128 boot samples, the final CPU state and the video snapshot. The separate
LCD program again produced two frames on both the saved core and native
compiler, with every pixel of the final frame matching the expected pattern.
Both examples passed with no skips.

On December 27, 2026, a separate process loaded only the 76 raised Ruby
files from the new gameplay import. It regenerated 6,954,161 bytes of
MLIR. This matched the previous Ruby-only export byte for byte and
differed from the 1,100,899-byte input core. After firtool and the
runner's Verilator preparation, the resulting 581,769 bytes of RTL
matched the file used by the running gameplay comparison.

The longer LCD test exposed a debugger error in both Arcilator builds.
At cycle 39,996 the CPU read `0xfe` from cartridge address `0x0101`.
Arcilator returned `0x18` from `n166_q`, the previous T80 input byte.
Before flattening, the runner now adds one `arc.tap` on the `GBse`
input `DI` to a separate simulation copy. The resulting signal
`gb_core/cpu/DI` is an eight-bit wire. The original staged and
wrapped-core MLIR files remained byte-identical to their previous
versions. Both builds returned `0xfe` on the read and `0xff` while
idle, and drew two frames in 1,200,000 cycles. All 144 rows of the
last frame matched the expected 160 alternating pixels. Both original
LCD examples passed again on a separate import. This covered staged,
normalized and freshly raised Verilator, both Arcilator sources, and
the native compiler running the raised Ruby hierarchy.

The full opt-in run and the two corrected LCD reruns covered all
83 examples under `spec/examples/gameboy/import` by file and full
description. The four [gameplay checks](2026_12_26_gameboy_import_gameplay_prd.md)
were included. They compare input responses, frame contents and CPU
state from boot to the lower chamber in Level 1.

## Implementation Checklist
- [x] Phase 1 scaffold added and wired.
- [x] Phase 2 Verilator normalization + trace harness implemented.
- [x] Phase 2 IR trace harness implemented.
- [x] Phase 2 Verilator-vs-IR parity assertion green.
- [x] Phase 3 Arcilator trace path implemented.
- [x] Phase 3 runtime parity enforced across all five runners.
- [x] Phase 3 explicit tool checks and failure diagnostics.
- [x] Phase 4 targeted and import-suite validation run.
