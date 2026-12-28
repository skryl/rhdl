# CIRCT workspace

These 15 projects live in one Git repository while their interfaces are
tested together. [projects.json](projects.json) names the proposed
`circtio` repositories and records the sibling source directories needed
for builds and standalone tests. Integration checks add toolchain and fixture
dependencies. There is no registry publication or repository transfer in
these tasks.

| Project | Owns |
| --- | --- |
| [circt-contracts](../circt-contracts) | Model and source map schemas, plan envelope |
| [circt-conformance](../circt-conformance) | Language-neutral input and output vectors |
| [circt-host](../circt-host) | Native typed CIRCT reader and import passes |
| [circt-runtime](../circt-runtime) | Rust engines, FFI, traces, plans and WebAssembly |
| [circt-rb](../circt-rb) | Seventeen SDK gems, including the Ruby frontend, interpreter and CLI |
| [circt-rb-examples](../circt-rb-examples) | Seven optional board libraries and the examples umbrella |
| [circt-js](../circt-js) | JavaScript `@circt/core` and `@circt/sim` packages |
| [circt-js-examples](../circt-js-examples) | JavaScript counter and testbench |
| [circt-rs](../circt-rs) | Rust frontend and compiler client |
| [circt-rs-examples](../circt-rs-examples) | Rust register and counter examples |
| [circt-visualizer](../circt-visualizer) | Shared schematic rendering library |
| [circt-web](../circt-web) | Browser UI, simulation workers and checked-in WebAssembly |
| [circt-desktop](../circt-desktop) | Electrobun shell and verified web bundle consumer |
| [circt-docs](../circt-docs) | Developer guide and runnable plugin example |
| [circt-workspace](.) | Source map of the projects, package installation and CI checks |

## Local setup

Keep Git symlinks enabled. The checkout's `lib/`, hardware example paths,
`docs/` and `web/` support earlier commands. Use the real directories in `packages/`
for Git operations, especially `git add`, `git diff` and `git ls-files`.
The legacy `rhdl.gemspec` is a local development descriptor. Public SDK
names start with `circt`. The root Gemfile resolves exact versions from
path sources, so installation can be tested before any package is published.

When upgrading an existing checkout, use a separate Git worktree if you
want to keep its local build products. Switching branches replaces some
directories with compatibility links. Git can remove ignored files under
those directories, including `web/dist`, `web/node_modules` and the Rust
`target` directories. Reinstall dependencies and rebuild native extensions
in the new worktree. Initialize submodules there before running board imports.

From the monorepo root, run `bundle install`, then select the smallest
check covering a change.

| Command | Coverage |
| --- | --- |
| `bundle exec rake packages:verify` | Validate project directories and Git revisions, source links, standalone workflows and the documentation |
| `bundle exec rake packages:check` | Check the dependency graph, build strict gems, install them in a temporary home, exercise the SDK without boards, and then install the examples |
| `bundle exec rake packages:contracts` | Check live compiler output against the shared schemas and binary header |
| `bundle exec rake packages:native` | Run the installation checks plus native Rust and gate builds, CLI export, a cross-frontend counter and an HDL to Ruby to MLIR round trip |
| `bundle exec rake packages:matrix` | Compare counter outputs from the packaged Ruby, JavaScript and Rust frontends with the Ruby interpreter across all five session backends |
| `bundle exec rake spec:short` | Fast project regressions |
| `bundle exec rake hygiene:check web:check` | Check project layout, fresh plans, simulator binaries, checkpoints and the production web bundle |

`packages:check` needs Ruby and the third-party gem dependencies. Compiled
checks require the pinned CIRCT distribution and a C++17 compiler.
Native checks also require stable Rust and Cargo. The optional
[cross-language matrix](../circt-conformance/README.md) additionally uses
Node.js 20.6 or newer, npm, tar, Arcilator and Verilator. See the
[SDK instructions](../circt-rb/README.md) and
[browser build guide](../circt-docs/docs/web_simulator.md). For the full workflow,
see [CI](../../.github/workflows/tests.yml).

The Ruby installation checks copy only the required third-party gems
and compiled extensions into a temporary gem home. They ignore installed
SDKs and boards, along with `CIRCT_WORKSPACE_ROOT`, `CIRCT_EXAMPLES_ROOT`
and `RHDL_MINIMAL_RUNTIME` in the test programs.

## Test an isolated component

Run `ruby packages/circt-workspace/verify.rb` before installing gems. It
checks the source tree, build order, platform workflows and linked sources.
Each entry in [projects.json](projects.json) lists its direct dependencies
under `requires`. Add a sibling here before using it in a workflow.
The web package's `desktop` link is optional. A web-only build can run
without the desktop shell.

Use `--snapshot` to export a project's committed files and all required
siblings to a new directory. For example, this exercises all the Ruby
gems from their own Gemfiles with no source files from the workspace.

```sh
out=$(mktemp -d)
ruby packages/circt-workspace/verify.rb --snapshot circt-rb-examples "$out/ruby"
(cd "$out/ruby/circt-rb" && bundle install && ruby test/packages.rb)
(cd "$out/ruby/circt-rb-examples" && bundle install && ruby ../circt-rb/test/packages.rb)
```

The export uses Git and tar. All required Git objects must already be
available locally. It never fetches missing objects or replaces an existing
directory. It omits Git history, local build output and uncommitted
edits. Commit changes to dependency metadata, source links and workflow
definitions before exporting. Dependency installation may need network
access. To check another component, replace `circt-rb-examples` with its
project name and follow that project's README.

After a split, the workspace's Git tree pins the component revisions. The
same verifier checks that all components are initialized and on the expected
commits, with the repository URLs recorded in `.gitmodules`. A mix of pinned
and ordinary source directories fails verification.

## Before extracting repositories

1. Check out the selected revision with submodules. Keep shared assets and
   board launchers in the workspace. Exclude ROMs, operating-system images,
   build caches and unrelated reference implementations from SDK releases.
2. Test each project in an empty directory with only its declared source
   dependencies. The host and runtime links used to assemble Ruby gems
   must resolve during packaging. The resulting gems contain regular files.
3. Pin cross-project revisions before moving any Git history. Replace
   sibling dependencies with released versions or an explicit workspace
   checkout and repeat the same installed-consumer tests.
4. Keep shared vectors and schema changes coordinated across producers and
   consumers. Verify that independent upgrades preserve saved-model handling
   and regenerate any affected browser binaries and board checkpoints.
5. Switch repository links and publication workflows only after the
   corresponding destinations exist. The stable rollback point is the
   annotated tag `circt-mlir-stable-2026-12-28`.
