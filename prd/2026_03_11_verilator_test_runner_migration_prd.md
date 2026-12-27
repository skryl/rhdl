# Verilator Test Runner Migration PRD

## Status

Completed 2026-12-27

## Context

SPARC64 established a public runner for full systems. The remaining
AO486 and Game Boy import specs had their own compilation and capture
code. This duplicated source selection and made their parity results
harder to compare with the command-line runners.

## Goals

1. Eliminate bespoke Verilator harnesses from example/system tests where a
   public runner abstraction should exist.
2. Route Verilator-backed tests through `HeadlessRunner` and/or
   `VerilatorRunner` style public APIs.
3. Keep unit seam tests for runner classes allowed when they do not create a
   custom Verilator binary path.

## Non-Goals

1. Rewriting every low-level compiler/verilator parity test in one shot.
2. Removing legitimate runner seam tests that use fake adapters for unit
   coverage.
3. Forcing cross-subsystem API convergence without first inventorying what the
   tests actually need from the harness.

## Runner inventory

| Scope | How tests drive Verilator |
| --- | --- |
| AO486 | The public `VerilatorRunner` builds staged Verilog and cleaned MLIR. Fetch, step and architecture checks use the headless runner. System vector tests use the runner's vector API. |
| Game Boy | `headless_runtime_support.rb` selects staged, normalized and regenerated Verilog through `HeadlessRunner`. The same capture code drives the compiled IR and Arcilator legs. |
| MOS6502 | Karateka uses `HeadlessRunner.new(mode: :verilog)` for the Verilator trace. |
| SPARC64 | Full systems use `HeadlessRunner` or `VerilatorRunner`. A component-level harness in `spec/support/sparc64/parity_helper.rb` drives generated input vectors for individual modules. |
| Direct runner tests | Apple II and Game Boy runner and CLI tests exercise their public `VerilogRunner` classes. The RISC-V harness also uses that class to compare thread counts and backend state. |

The remaining `--cc` invocation in the specs belongs to the SPARC64
component harness. It takes arbitrary ports and an input vector plan.
A CPU runner cannot exercise that interface.

## Phased Plan

### Phase 1: Inventory And Policy

#### Red

1. Audit the existing spec tree for bespoke Verilator harness patterns.
2. Separate true custom harnesses from acceptable public-runner usage.

#### Green

1. Record the inventory and target migration policy.
2. Treat SPARC64 as the first completed subsystem.

#### Exit Criteria

1. The repository has a current inventory of custom Verilator harness tests.
2. SPARC64 is confirmed clean on the public runner path.

### Phase 2: AO486 Migration

#### Red

1. Identify the exact APIs the AO486 parity tests need from
   `CpuParityVerilatorRuntime`.
2. Add/adjust runner-facing tests for the missing surface.

#### Green

1. Move AO486 Verilator-backed tests onto public runner/runtime APIs.
2. Remove direct custom harness usage from AO486 specs where the public path is
   sufficient.

#### Exit Criteria

1. AO486 import parity/correctness specs no longer build bespoke Verilator
   harnesses directly.

### Phase 3: GameBoy Migration

#### Red

1. Identify the trace/video/state APIs the GameBoy import parity tests need.
2. Add public-runner support for those outputs where missing.

#### Green

1. Replace ad hoc Verilator trace harnesses with runner-backed collection.
2. Remove custom `verilator_obj` build logic from the specs.

#### Exit Criteria

1. GameBoy import parity specs no longer own custom Verilator harness code.

### Phase 4: Naming / Direct-Runner Cleanup

#### Red

1. Inventory specs that still instantiate `VerilogRunner` directly when
   `HeadlessRunner` or `VerilatorRunner` is the intended public surface.

#### Green

1. Normalize direct construction where it improves consistency without harming
   unit seam coverage.

#### Exit Criteria

1. Public-facing Verilator test paths consistently use `HeadlessRunner` or
   `VerilatorRunner`.

## Acceptance Criteria

1. No example/system spec builds a bespoke Verilator harness when a public
   runner abstraction exists for that use case.
2. SPARC64 remains green on the public `VerilatorRunner` path.
3. The remaining migration work is tracked by subsystem instead of being hidden
   inside ad hoc test helpers.

## Verification

On December 27, 2026, a scan for `--cc` in `spec/` found only the
SPARC64 component parity helper. The AO486 staged benchmark calls
`VerilatorRunner.build_from_staged_verilog`. The Game Boy gameplay and
LCD comparisons use the headless capture helpers, and the MOS6502
Karateka test selects `HeadlessRunner.new(mode: :verilog)`.

The RISC-V public runner completed the same 200,000-cycle program with
the default Verilator build and a four-thread build. The final PC and
registers x1, x2 and x3 agreed.

The opt-in run covered the public system runners on Game Boy, AO486,
MOS6502, Apple II, RISC-V and SPARC64. The Game Boy boot and frame
comparisons passed on rerun, including 1,000 frames against Verilator.
The SPARC64 runner tests exercised single-core programs and the
two-core guest. A final source scan again found only the component
parity helper invoking `--cc` directly in the specs.

## Implementation checklist

- [x] Identify runner interfaces for full systems and retain isolated
  component vector tests.
- [x] Move AO486 source selection, compilation and capture into the
  example runners.
- [x] Use the Game Boy headless runner for trace and frame capture.
- [x] Select MOS6502 through the headless runner. Retain direct calls
  in tests of the runner and its command-line options.
- [x] Verify the real example paths together in the opt-in suite.
