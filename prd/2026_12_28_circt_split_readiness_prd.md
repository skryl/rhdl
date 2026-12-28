# Rehearse the CIRCT project split from the reorganization branch

**Status** In Progress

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
- [ ] **2. Component boundaries.** Start with missing standalone tests and
  incorrect dependency declarations. Supply the component checks, then
  validate complete source trees and reject incomplete or stale Git pins.
  Exit when a clean local rehearsal and deliberate failures exercise both
  the single repository and the linked workspace.
- [ ] **3. Documentation and CI.** Find broken links and missing prerequisites
  from a fresh checkout. Check the Ruby shell example, local guides and
  workflow definitions. Exit when the checks run without hosted siblings.
- [ ] **4. Integration.** Repeat the affected installation and cross-project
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
