# Select tests by runtime

**Status** Completed 2026-12-27

## Context

At `d00747d9` two RSpec workers ran 6,650 examples in 3 h 33 min.
The 558 slow examples used 21,634 worker seconds. The other 6,092
used 3,163 seconds. Suite and context setup added another 230 seconds.
The old sequential task also started hundreds of Ruby processes.
Browser tests can spend minutes booting xv6 twice even for a UI change.

## Goals and non-goals

Give development a fast default, keep the ability to target a subsystem,
and preserve the existing regression coverage and test deadlines. Use
stable selections on a fresh checkout with no timing file. Avoid changing
the simulator or making observed wall time a pass condition.

## Plan and implementation checklist

- [x] **Ruby selection.** Reproduce the missing level commands. Add
  scoped short, med and full runs in sequential and parallel modes.
  Exit when costly setup is excluded before discovery and a dry run
  proves the selections are nested, without duplicated loaders.
- [x] **Browser selection.** Establish which files require a long boot
  or extra runtime. Provide the three Bun commands and verify their
  membership and failure handling without booting xv6 for this change.
- [x] **Adoption.** Replace the slow development default, document how
  to choose the smallest applicable command, and verify a real short
  run plus targeted tests. Check CI still exercises the existing gates.

## Acceptance criteria

An ordinary iteration can run one test or a fast group. Medium coverage
includes routine integration tests. Full coverage opts into long boots,
source coverage, gameplay comparisons and profiles. Failures propagate
and explicit requests for unknown levels or scopes fail clearly.

## Risks and mitigations

First use can include tool startup, compilation or shared setup. Check
wall time as well as reported example time. Keep whole-board tests out
of the fast path even if a warm run was cheap. Match actual paths before
loading dynamically generated specs. Compare test identities with their
multiplicity because some descriptions repeat across contexts.

## Selection and verification

The first `spec:short` invocation failed with an unknown task. Four
inventory tests also failed. A subsequent routing test caught the string
`0` enabling a long run. The six new tests and all 85 existing Rake
tests passed after the routing and selection changes.

The [Ruby file groups](../spec/support/spec_levels.rb) use the following
measurements. The times in the last column are sums of example times
from the earlier all-options run, excluding setup and seven new tests.

| Level | Selected files | Examples discovered | Prior worker seconds |
| --- | ---: | ---: | ---: |
| Short | 154 | 2,251 | 64.6 |
| Med | 351 | 5,253 | 675.5 |
| Full | 634 | 6,657 | 24,797.6 |

- A single process ran short in 53 seconds on one logical CPU. The
  scoped Game Boy short command took six seconds for 329 examples.
  Both passed with zero pending cases. The first checkout had seven
  skips due to an absent reference and a missing installed library.
  Restoring these dependencies passed all 41 affected checks.
- Dry discovery in one and two workers matched by source path and
  description, counting repetitions. Full retained the 6,651 examples
  from `1930d45f` and added six. CI explicitly selects `'pspec[all]'`,
  retaining the former 6,093 examples and adding the same six. Full
  enables four opt-ins even with an empty inherited environment.
  Short and med cleared all four in both workers.
- A disposable project with one example per level verified selection
  and propagation of intentional failures through both runners. This
  avoided running the multi-hour workload to validate the selector.
- TypeScript and all 524 web unit tests passed. The two new tests cover
  prerequisites and exclusions. A separate discovery check used tiny
  test files with the real paths. It found 103 unit files, 120 files in
  med without mruby, 122 in med with mruby and all 124 in full. Each
  browser selection retained the five required CI files exactly once.
  Missing build, terminal and boot prerequisites failed the relevant
  preflight before any long test ran.
- Repository hygiene passed. The [developer guide](../docs/circt.md#test-levels)
  describes selecting a level and targeting an individual file.
