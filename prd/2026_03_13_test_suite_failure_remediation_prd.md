# Test Suite Failure Remediation PRD

**Status:** Completed 2026-12-12
**Date:** 2026-03-13

## Context

A full test suite run across all 8 scopes revealed 254 failures grouped into 10 distinct failure families. Two scopes (hdl, mos6502) are fully green. Six scopes have failures that trace back to a small number of root causes.

## Goals

- Fix all 254 test failures across the 6 affected scopes.
- Do not break currently passing tests.

## Non-Goals

- Performance optimization.
- New feature work.
- Fixing pending/skipped tests.

## Failure Families

### Family 1: IR Compiler Codegen — wrong argument count (~177 failures)
- **Scopes:** lib (22), gameboy (155)
- **Root cause:** Generated Rust calls `evaluate_inline(signals)` but the function signature now requires 3 args (`signals`, `wide_hi`, `overwide_ptrs`).
- **Key files:** IR compiler codegen (likely `lib/rhdl/sim/native/ir/` Rust template generation)
- **Failing specs:**
  - `spec/rhdl/sim/native/ir/ir_compiler_vcd_spec.rb` (22 failures)
  - `spec/examples/gameboy/hdl/cpu/sm83_spec.rb` (149 failures)
  - `spec/examples/gameboy/utilities/cli_spec.rb` (6 failures, IR compile backend)

### Family 2: ao486 SystemStackError in `strip_trailing_loc` (35 failures)
- **Scopes:** ao486
- **Root cause:** Infinite recursion in `lib/rhdl/codegen/circt/import.rb:3897` — regex in `strip_trailing_loc` triggers deep recursive resolution chains via `normalize_value_token` → `lookup_value` → recursive `resolve_llhd_stop_env`/`resolve_llhd_branch_stop_env`.
- **Failing specs:**
  - `spec/examples/ao486/import/cpu_importer_spec.rb` (3 failures)
  - 16 unit specs under `spec/examples/ao486/import/unit/ao486/` (32 failures)

### Family 3: ao486 Compilation failed — fast path blocker (10 failures)
- **Scopes:** ao486
- **Root cause:** `RuntimeError: compiled fast path requires runtime fallback for combinational assigns`. Design too complex for compiler fast path.
- **Failing specs:**
  - `spec/examples/ao486/hdl/cpu_parity_package_spec.rb` (1)
  - `spec/examples/ao486/hdl/cpu_parity_runtime_spec.rb` (4)
  - `spec/examples/ao486/hdl/cpu_parity_verilator_runtime_spec.rb` (4)
  - `spec/examples/ao486/hdl/cpu_trace_package_spec.rb` (1)

### Family 4: CIRCT assign preservation — extra `[:signal, N]` element (7 failures)
- **Scopes:** lib
- **Root cause:** Roundtrip assigns return an unexpected extra signal element at the beginning of the array.
- **Failing specs:**
  - `spec/rhdl/codegen/circt/assign_preservation_spec.rb` (7 failures)

### Family 5: Gameboy speedcontrol clock logic (5 failures)
- **Scopes:** gameboy
- **Root cause:** Clock enable/divider outputs always 1 instead of expected phase patterns.
- **Failing specs:**
  - `spec/examples/gameboy/hdl/speedcontrol_spec.rb` (5 failures)

### Family 6: Apple2 arcilator runner (3 failures)
- **Scopes:** apple2
- **Root cause:** `ArgumentError: wrong number of arguments (given 0, expected 1)` in `compile_arcilator` at `arcilator_runner.rb:392`, plus nil RAM read in render spec.
- **Failing specs:**
  - `spec/examples/apple2/runners/arcilator_runner_build_spec.rb` (2 failures)
  - `spec/examples/apple2/runners/arcilator_runner_render_spec.rb` (1 failure)

### Family 7: Apple2 IR timeout (2 failures)
- **Scopes:** apple2
- **Root cause:** IR simulator compilation and JIT backend exceed test timeouts (10s/60s).
- **Failing specs:**
  - `spec/examples/apple2/hdl/apple2_spec.rb` (2 failures)

### Family 8: Sparc64 timeout in `apply_patch_file!` (3 failures)
- **Scopes:** sparc64
- **Root cause:** `Timeout::Error` during `run_command` in `system_importer.rb` when staging source bundles.
- **Failing specs:**
  - `spec/examples/sparc64/import/system_importer_spec.rb` (3 failures)

### Family 9: ao486 Verilog tree strategy syntax error (2 failures)
- **Scopes:** ao486
- **Root cause:** Generated `import_all.tree.sv` has invalid `reg in_reset = 1;` syntax.
- **Failing specs:**
  - `spec/examples/ao486/import/system_importer_spec.rb` (2 failures)

### Family 10: Miscellaneous one-offs (5 failures)
- **lib** (4):
  - `spec/rhdl/codegen/circt/api_spec.rb` — array signal rewrite (1), backedge state (1)
  - `spec/rhdl/codegen/circt/import_cleanup_spec.rb` — seq.firmem preservation (1)
  - `spec/rhdl/sim/native/ir/simulator_load_spec.rb` — missing expected RuntimeError (1)
- **riscv** (1):
  - `spec/examples/riscv/zawrs_extension_spec.rb` — wrs.nto/wrs.sto triggers illegal-instruction trap

## Phased Plan

### Phase 1: Family 1 — IR Compiler Codegen (highest impact, ~177 failures)
1. Red: Confirm `ir_compiler_vcd_spec.rb` fails with argument mismatch.
2. Green: Update Rust codegen template to pass all 3 required args to `evaluate_inline`.
3. Verify: `spec[lib]` IR compiler specs + `spec[gameboy]` sm83 + cli specs go green.

### Phase 2: Family 2 — ao486 stack overflow (35 failures)
1. Red: Confirm `cpu_importer_spec.rb` fails with SystemStackError.
2. Green: Break recursion cycle in `strip_trailing_loc` / resolution chain.
3. Verify: ao486 import specs go green.

### Phase 3: Family 3 — ao486 fast path blocker (10 failures)
1. Red: Confirm parity specs fail with RuntimeError.
2. Green: Either extend fast path to handle the combinational assigns or add fallback.
3. Verify: ao486 parity/trace specs go green.

### Phase 4: Family 4 — Assign preservation (7 failures)
1. Red: Confirm assign_preservation_spec fails.
2. Green: Fix roundtrip to not prepend extra `[:signal, N]`.
3. Verify: assign_preservation_spec goes green.

### Phase 5: Family 5 — Speedcontrol (5 failures)
1. Red: Confirm speedcontrol_spec fails.
2. Green: Fix clock enable/divider logic.
3. Verify: speedcontrol_spec goes green.

### Phase 6: Family 6 — Arcilator runner (3 failures)
1. Red: Confirm arcilator_runner_build_spec fails.
2. Green: Fix `compile_arcilator` argument and nil RAM read.
3. Verify: arcilator specs go green.

### Phase 7: Families 7-10 — Timeouts and one-offs (12 failures)
1. Investigate and fix timeout thresholds or underlying slowness.
2. Fix ao486 tree strategy Verilog syntax.
3. Fix misc one-offs (api_spec, import_cleanup_spec, simulator_load_spec, zawrs).
4. Verify each fix individually.

## Exit Criteria

- All 254 failures resolved.
- No regressions in currently passing scopes (hdl, mos6502).

## Risks and Mitigations

| Risk | Mitigation |
|------|------------|
| IR codegen fix breaks other backends | Run full lib + gameboy suites after change |
| ao486 recursion fix changes import semantics | Verify all ao486 import specs, not just previously failing ones |
| Fast path changes affect other architectures | Run mos6502 + riscv as regression check |
| Timeout fixes are environment-dependent | Increase timeouts conservatively; verify on CI |

## Implementation Checklist

- [x] Family 1: IR compiler codegen arg mismatch
- [x] Family 2: ao486 stack overflow in strip_trailing_loc
- [x] Family 3: ao486 fast path blocker
- [x] Family 4: CIRCT assign preservation
- [x] Family 5: Gameboy speedcontrol
- [x] Family 6: Apple2 arcilator runner
- [x] Family 7: Apple2 IR timeout
- [x] Family 8: Sparc64 timeout
- [x] Family 9: ao486 Verilog tree strategy
- [x] Family 10: Miscellaneous one-offs

## Branch verification on 2026-12-12

The March failure counts above describe the original run. This
follow-up starts at `codex/circt` commit `5eac35e`, 27 commits ahead of
`master`. PR #258's RSpec job failed and the logs expired. Subsequent commits
had already corrected some March failures, including the compiler call arity.
Use the checks below to assess the current revision.

### Scope and acceptance

The goal is a clean run of the default CI suite with native simulators and
pinned reference sources. Record the scope of opt-in stress tests separately.
Do not make failing examples pending or count a dry run as a pass.

### Implementation plan

- [x] Reproduce test discovery on a clean checkout. Seven load errors exposed
  dependencies on untracked SPARC64 and Game Boy imports. Resolve generated
  inputs at execution time and verify all files load with RSpec dry-run.
- [x] Reproduce compiler tool drift with firtool 1.165.0. Install the verified
  1.143.0 release with its matching LLVM tools and confirm the dependency
  installer and ARC preparation specs on Linux.
- [x] Repair CIRCT import, export and native simulation. Exercise long LLHD
  loops, shared expressions, clocked memories, hierarchy connections, and
  wide values with focused tests. Require the native Rust checks and Ruby
  integration checks to agree.
- [x] Verify each example system against its existing reference, including
  processor boot and memory timing checks. Fix shared causes before retrying
  individual cases. Keep real simulator assertions.
- [x] Run the complete default suite, record remaining pending examples
  separately and verify the CI configuration against the current tree.

### Risks and mitigations

A full reference import and repeated Verilator builds can exceed CI budgets.
Reuse builds and process-local imports while isolating mutable simulator
state. Compare native outputs and register values across backends to catch
behavior changes hidden by successful parsing. Use the test workflow's Ruby
3.3 series for reproducibility.

### Verification notes

The clean checkout originally failed during RSpec discovery. With discovery
restored, the first complete diagnostic run reported 33 failures and 112
pending examples across 6,397 examples. Its workers had loaded the earlier
AO486 and SPARC64 implementations. The following checks cover those failures
and exercise reference comparisons that the previous run skipped.

- All seven native simulators loaded with `bundle exec rake native:check`.
  The three native IR crates passed 33 Rust tests in total.
- All 26 default AO486 IR boot checks passed together. The BIOS, L1 cache
  and interrupt checks follow CPU milestones. Relocation tests explicitly
  load the FreeDOS image. The default image remains MS-DOS 6.22.
- The headless interface test exceeded ten seconds when it compiled
  Verilator before other examples. Its seven-example file passed in 49
  seconds with the runner build timeout. All 1,614 examples in that
  parallel group then passed together.
- The four opt-in AO486 CPU comparisons passed for instruction fetch,
  writeback, benchmark results and final architectural state.
- The SPARC64 S1 top-level comparison passed within the original 480-second
  bound. The load/store unit matched all 133 Verilator outputs on each of
  ten vectors. The dual Wishbone bridge passed after correcting active-low
  reset handling.
- The Apple II testbenches ran seven previously skipped VHDL comparisons.
  The SPARC64 native runner suite passed all 18 examples using a temporary
  import, including S1Top detection on all three native IR backends.
- Five MOS6502 comparisons had skipped because of invalid relative imports.
  Compiler and Verilator now each check the first million opcodes and both
  HiRes pages through 20 million ISA cycles. The default JIT test checks
  4,000 instructions. The current JIT evaluates expression trees at runtime,
  so its multi-hour 20-million-cycle comparison runs separately with
  `--tag slow`. The complete opt-in stress suite was not run.

### Default suite result

The local run at `a215650` completed in 15 minutes 38 seconds with
exit status 0. The four RSpec processes ran 6,413 examples in total.
6,316 passed, 97 were pending and none failed.

```sh
bundle exec rake native:build native:check
PARALLEL_TEST_PROCESSORS=4 RSPEC_QUIET_OUTPUT=1 bundle exec rake pspec
```

This Linux run used Ruby 3.3.11, the pinned CIRCT release, Verilator 5.032,
GHDL, the reference submodules and all seven native simulators. An additional
RSpec formatter recorded individual results as workers ran. The four
random seeds were 31911, 856, 26186 and 54753.

| Pending examples | Reason |
| ---: | --- |
| 89 | Game Boy CPU, graphics, audio, timer, speed control and RTC behavior tracked as pending in the specs |
| 5 | Three Apple II dead-test ROM checks and two Game Boy checks requiring `tobu.gb` |
| 2 | Opt-in GPU comparisons |
| 1 | Unimplemented MOS6502 netlist mode |

### CLI follow-up on GitHub Actions

[Run 48931821160](https://github.com/skryl/rhdl/actions/runs/48931821160)
reported ten timeouts. Five CLI help cases ran twice because parallel
workers loaded both the CLI aggregation file and the individual specs.
Directory discovery now loads the individual files once. Running
`bundle exec rspec spec/rhdl/cli_spec.rb` alone still loads the original
229 examples.

Bundler evaluated the gemspec on each CLI dispatch and traversed Linux and
build directories. With 90,000 temporary files under the Linux submodule,
`examples sparc64 --help` took 5.24 seconds. Selecting the tracked files
within the package roots reduced the file count from 91,828 to 595 and
the same command took 1.49 seconds. Source archives retain file discovery
without Git. A new spec checks the package contents. Example dispatch tests
use the existing 30-second subprocess budget from the AO486 CLI suite.

The combined CLI directory, aggregation file and gemspec run passed all
543 examples in 57.55 seconds with that test tree present. Discovery without
the aggregation file also selected 543 examples. Subsequent parallel totals
will differ from the earlier run because duplicate examples are gone.
