# Rehearse the CIRCT project split from the reorganization branch

**Status** Completed, 2026-12-29

## Context

The package layout and the stable compiler transition have separate history.
Rehearsing the split in local Git repositories exposed issues that a shared
checkout hides. In particular, release tasks still targeted the development
gemspec, some checks only inspected the parent Git index, and several tests
and setup instructions relied on siblings or initialized board references.

## Goals and non-goals

Keep the branch usable with a single checkout. Give each component a test
entry point that also works after extraction. Check the project map, links,
source dependencies and Git revisions offline. Preserve direct Ruby use,
verified MLIR, native backends, saved models and browser assets.

This change does not publish packages, change GitHub organizations, replace
the stable branch, or switch the live simulator to a different deployment.

## Phases, exit criteria and implementation checklist

- [x] **1. Checkout safeguards.** Reproduce the Bundler release tasks and
  missed nested files. Disable checkout publishing, check both Git indexes,
  and protect line endings for hashed inputs. Exit with focused regression
  tests and matching browser build records.
- [x] **2. Component boundaries.** Start with missing standalone tests and
  incorrect dependency declarations. Supply the component checks, then
  validate complete source trees and reject incomplete or stale Git pins.
  Exit when a clean local rehearsal and deliberate failures exercise both
  the single repository and the linked workspace.
- [x] **3. Documentation and CI.** Find broken links and missing prerequisites
  from a fresh checkout. Check the Ruby shell example, local guides and
  workflow definitions. Exit when the checks run without hosted siblings.
- [x] **4. Integration.** Repeat the affected installation and cross-project
  checks. Compare the ordinary suite in the split checkout with the hardware
  regression on the branch. Investigate any failures before closing the phase.

## Acceptance criteria

A developer can validate the projects from the branch with no organization
credentials. The same checks detect missing sources and mismatched revisions
when projects become Git submodules. Each project has its own verification
path. Branch tests cover the checkout, independent installations and the
compiled design boundary. The stable repository remains unchanged.

## Risks and mitigations

- A parent checkout can supply files an extracted component forgot. Exercise
  clean, isolated directories and verify dependency declarations explicitly.
- Ignored products can mask missing committed files. Exercise Git snapshots
  and keep generated artifacts outside the source directories.
- Checkout line-ending conversion can invalidate browser source digests.
  Pin affected files to LF and verify all shipped build records.
- Board tests require separate reference sources. Document the smallest
  needed checkout and make unexpected skips fail in CI.

## Verification notes

- Bundler left three release subtasks visible and the original hygiene check
  missed files in the web repository. All 102 task and CLI regressions now
  pass. A checkout with automatic CRLF conversion preserved all 83 stamped
  source hashes. The 12 shipped simulator binary hashes also matched.
- A standalone Ruby SDK checkout lacked a Gemfile and an independent test
  launcher. The JavaScript examples used an undeclared sibling. Both now
  pass outside the parent checkout using just their dependency snapshots.
- Sixteen Git fixture checks cover the two layouts, dependency mistakes, mixed
  or stale submodule pins, untracked targets and existing output directories.
  A separate local clone of the 14 pinned components also passed. The SDK
  and example gem checks passed again from its extracted sources.
- Moving the guides into their project fixed ten broken links in the original
  isolated checkout. All 214 standalone links and 624 links across 69 guides
  in the branch resolved. The quick start printed both expected values with
  RubyGems disabled. All 16 workflows passed actionlint.
- The regular test suite in a fresh checkout of the split projects passed
  6,271 examples with strict pending checks. The complete browser suite
  passed 569 tests. The isolated web component also passed all 535 unit
  tests, its production build and the worker and simulator checks.
- The reorganized branch passed 138 focused examples and the shared artifact
  checks. All 25 gems installed independently. The three packaged frontends
  matched the Ruby reference on five backends for both counter widths,
  covering 390 pin vectors across 30 combinations.
- A dirty project map and links through untracked paths could produce a
  broken export. The verifier now refuses uncommitted dependency metadata,
  external aliases and missing Git objects. A partial clone with a local
  promisor failed without fetching or leaving an incomplete directory.
- A preinstalled board gem changed the available CLI commands. The isolated
  gem home now contains only the selected third-party dependencies and
  freshly built packages. The checks passed against a separate bundle with
  older installations and validated the loaded Fiddle version.
- The Ruby interpreter produced the same 514 accumulator samples on Ruby
  3.1, 3.3, 3.4, 4.0 and 4.1 with RubyGems disabled and no tools on PATH.
  An isolated Ruby 4.1 install exposed the missing tsort dependency in the
  SPARC64 loader. Both standalone Gemfiles now pass on Ruby 4.0 and 4.1.
- A fresh clone of `19e8bec5` passed all 2,346 short examples with strict
  pending checks. All five [branch CI jobs](https://github.com/skryl/rhdl/actions/runs/52414970912)
  passed, including the Ruby 3.1 and 4.1 checks, 6,293 regular examples
  and 18 Chromium checks against the production build.
- The quick start worked in IRB without loading the native runtime. The
  documented frontend passed all 16 inputs on each of the five simulators.
  Independent snapshots ran the Ruby half adder, the CPU8 program with
  just four CIRCT gems, the JavaScript counter and both Rust designs.
- The full hardware suite at the split source `2a450ee8` passed all 6,829
  examples in 648 files with strict pending checks and seed 55682.
  One worker completed 3,247 examples. A session restart interrupted the
  other after 1,493 examples, during the 1,000-frame Game Boy trace.
  We verified both workers against the seeded inventory and resumed the
  remaining 2,089 examples, including the interrupted trace. Every example
  was accounted for, with zero failures and zero pending.
- All five Prince of Persia execution paths matched 17 display checkpoints
  apiece. The raised path regenerated MLIR from elaborated Ruby. The SPARC64
  dual-core test compared each acknowledged Wishbone transfer on five paths
  against the staged RTL in Verilator. The AO486 tests booted DOS on two
  backends, and the RISC-V tests exercised xv6 shell input and output.
- A fresh public [workspace checkout](https://github.com/circtio/circt-workspace/tree/0811e57ca46d7e21b1981cf836c721a0ec16d7f8)
  matched the 14 component revisions. It passed 2,346 short examples,
  the 83 browser input checks, all 12 binary checks and 628 documentation
  links. The [workspace CI run](https://github.com/circtio/circt-workspace/actions/runs/52429362767)
  passed alongside each component workflow.
