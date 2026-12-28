# CIRCT package reorganization

**Status** Completed, 2026-12-28

## Context

The tagged baseline `circt-mlir-stable-2026-12-28` (PR #266) verifies CIRCT
MLIR at the frontend boundary. Its source tree still ties the compiler, native
engines, examples, CLI and applications together through checkout-relative
paths. The name `circt` on RubyGems currently provides only the independent
verifier preview. The npm organization owns the `@circt` scope.

## Goals and non-goals

Give each planned repository a directory under `packages/` and a runnable
contract in this monorepo. Package Ruby modules and example systems separately.
Support `require 'circt'` as the umbrella and focused loads such as
`require 'circt/core'`. Keep `require 'rhdl'`, the tool-free interpreter,
legacy CLI, existing board workflows and saved models working. Share hardware
conformance cases between frontends. Preserve the distinction between
importing, raising and compiling. Keep ROMs out of SDK releases.

Publishing packages, moving Git history, retiring the Ruby interpreter and
transferring code to the GitHub organization are outside this change.

## Phased plan and implementation checklist

- [x] **1. Package contracts.** Reproduce missing entry points, record the
  repository map, then build a dependency graph and verify each package in
  isolation. Exit when packaging detects undeclared dependencies, missing
  sources and duplicate file owners.
- [x] **2. Host and Ruby.** Reproduce missing focused loads and pure Ruby
  startup. Move the shared host and Ruby libraries into their package roots,
  separate backend registration, add versioned path dependencies and retain
  the compatibility loader. Exit when independent installs can compile,
  simulate and reload models, including an interpreter run without gems or tools.
- [x] **3. Engines and SDKs.** Start with missing Cargo and JavaScript entry
  points. Build native libraries, the Rust and JavaScript clients and examples,
  and compare their MLIR output with the pinned compiler. Exit with real SDK
  and engine tests and no placeholder projects.
- [x] **4. Boards and applications.** Check that installed examples can load
  without the original checkout. Move board libraries, web UI, desktop shell
  and shared visualization code. Retest standalone package loading, legacy
  runners, browser behavior and packaged simulator provenance.
- [x] **5. Integration.** Reproduce clean-checkout path issues, then exercise
  package installs, contracts, CLI, CI and web deployment checks. Document the
  migration and make the checks repeatable for future repository extractions.

## Acceptance criteria

The 15 planned source roots have real contents. All 17 SDK and eight example
gems have stable require paths and explicit dependency versions. An isolated
build uses only declared inputs. The same test vectors exercise independently
installed SDKs. The original RHDL workflow and existing continuous integration
checks remain available. No registry or repository migration occurs in CI.

## Risks and mitigations

- Symlinks can hide missing files during development. Inspect packaged file
  lists and test artifacts from an unrelated working directory.
- Separating simulators can couple default registration to require order.
  Check single-backend and umbrella loads in fresh processes.
- Moving host code can invalidate build records. Check source bytes, fresh
  model inputs and shipped binaries together.
- Long hardware builds can obscure basic layout failures. Start with focused
  checks, then exercise affected integration workflows in CI.

## Verification log

- The package load check initially stopped at missing `circt-core`.
  A separate installed CLI check exposed missing optional board dependencies.
  Isolated builds and installs now pass for all 25 gems, including the
  reference interpreter with gems disabled and no compiler on PATH.
- The native install test exercised six engines. The contract test reads
  real manifests, debug maps and RHDP files. The installed round trip
  imports SystemVerilog, raises Ruby, re-elaborates that class and drives
  the resulting native model.
- The standalone reader and pass-enabled host passed CTest. All 69 original
  Rust IR tests are present in the 82-test runtime workspace. All three
  frontends passed the clocked counter checks.
- The first web verification rejected mismatched Game Boy checkpoints.
  Cold boot through Level 1 on each compiled backend regenerated all three
  bundles, including state restoration and 1,024 subsequent dots. The 12
  simulator artifacts passed fresh web verification, the browser passed
  535 unit tests and 21 Chromium scenarios, and the Linux desktop package
  contained the verified production web files.
- A second detached checkout ran `bundle install --local`, project
  hygiene, isolated package checks, the live contract test, `web:check`
  and production bundle verification. Its generated presets and working
  tree stayed clean. Both updated GitHub Actions workflows passed actionlint.
- The developer guide's external frontend passed all 16 input vectors
  on the interpreter, JIT, compiler, Arcilator and Verilator. No new
  coordinated release or GitHub organization migration is part of this PR.
- Launching Bundler from a board directory initially dropped the workspace
  path gems. Resolving the glob from the Gemfile directory preserves all 25
  gems and passes a frozen-lockfile regression test from `examples/gameboy`.
- An archive of just the Ruby sources originally produced a strict core gem
  without its host. Builds now reject missing host or runtime trees and
  incomplete Cargo packages. With all declared siblings present, a fresh
  RubyGems home installed both umbrellas and all 25 gems from local archives.
  The packaged JavaScript and Rust examples also ran outside the checkout.
- Six register vectors from models built at the stable tag replayed on all
  five SDK backends without CIRCT. The native compiler used Rust and a linker
  to populate its cache on first open. All five replayed with an empty PATH
  once the native cache was warm.
- The opt-in `packages:matrix` task runs packaged Ruby, JavaScript and Rust
  counters through all five session backends. Both widths matched the Ruby
  reference across 30 combinations and 390 pin vectors. A temporary copy
  with the JavaScript increment disabled failed at the first rising edge
  after reset. The short test tier does not run the matrix.
