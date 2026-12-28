# CIRCT conformance vectors

Each frontend implements a circuit independently and compares observed outputs
with the same inputs and expected results. The vectors are plain JSON and
do not require a library. Standalone package tests have no dependency on
this directory. Run these cross-package checks from the workspace root with
the pinned CIRCT tools on `PATH`, the Ruby bundle installed and the native
interpreter built.

```sh
(cd packages/circt-js-examples && npm ci --offline --ignore-scripts && npm run test:conformance)
bundle exec ruby packages/circt-rb/test/conformance.rb
bundle exec ruby packages/circt-runtime/test/conformance.rb
```

The JavaScript test runs its emitted MLIR through Arcilator. The Ruby
check compares the dependency-free reference simulator with the native
interpreter. The Rust frontend check uses the native interpreter.
Add `--all` to the Rust command to include the JIT and ahead-of-time compiler.

## Check the packaged frontends together

Run `bundle exec rake packages:matrix` from the monorepo root when changing
a package boundary or preparing to split repositories. The task builds the
Ruby SDK into a fresh gem home, packs `@circt/core` locally and builds the
Rust example against a local crate archive. The JavaScript and Rust programs
produce MLIR bytecode. The Ruby frontend elaborates its own counter.

All three designs run on the Rust interpreter, JIT, native compiler,
Arcilator and Verilator through the same session API. The test checks the
low and high clock phases against the [Ruby reference](../circt-rb/test/counter_vectors.rb)
and the expected values in the shared vectors. The two widths currently
exercise 30 combinations and 390 pin updates. Use the individual checks
above for a faster test of one frontend.

## Synchronous counter

[counter.json](counter.json) uses format `circt.conformance.counter.v1`.
Every case starts a fresh unsigned counter with `bits` bits. Assert the
active-high synchronous `reset` input for one rising `clock` edge to set
`count` to zero. Deassert reset, then increment modulo 2 raised to `bits`
on each rising edge. After settling, read `count` and compare it with the
next entry of `counts`. The initial reset edge has no corresponding entry.

The two-bit case crosses zero. The five-bit case must progress past three.
The pair catches both missing truncation and a hard-coded two-bit width.
Each count is an unsigned integer represented exactly by JavaScript numbers.
Add a new format identifier before changing the timing or numeric encoding.
