# CIRCT artifact contracts

The compiler accepts HW/Comb/Seq MLIR text or bytecode. The current host
checks it with `firtool-1.143.0`. The top, verified bytecode and provenance
travel with the design. Each simulator decides how to lower it.

| Artifact | Contract | Consumer |
| --- | --- | --- |
| `manifest.json` | [Model ABI 1](schemas/model.schema.json) | Model loader and backend registry |
| `sources.json` | [Source map v1](schemas/source-map.schema.json) | Source hints, debugger and assertion diagnostics |
| `*.rhdp` | [Rust plan v1 envelope](runtime-plan.json) | Rust interpreter, JIT, compiler and WebAssembly |
| `counter.json` | [Clocked counter v1](schemas/counter.schema.json) | [Shared conformance vectors](../circt-conformance/README.md) |

## Identity and compatibility

* The model fingerprint binds verification inputs, the compiler release and
  the resulting bytecode. Model identity also covers the top, profile,
  lowering options, backend, target and ABI. Port directions and widths are
  part of the execution interface.
* The source map fingerprint is the SHA-256 digest of **verified bytecode**.
  Check the map against the same design. The manifest binds the optional
  sidecar through `source_sha256`. Operation locations describe the producer's
  source and give the raiser hints. Treat paths as labels.
* A Rust plan starts with a 76-byte little-endian header. Its checksum covers
  the first 44 bytes and the payload, excluding the checksum itself. The
  [encoder](../circt-rb/gems/circt-sim-rust/lib/rhdl/sim/native/ir/plan_encoder.rb)
  and [decoder](../circt-runtime/ir/common/runtime_plan.rs) define the
  versioned payload. Other backends are free to use their own format.
* Checksums detect stale files and accidental corruption. Use artifacts from
  trusted producers. Loading a native model can execute code.

## Test this package

From this package directory, use Ruby 3.3 and Bundler to validate every
Draft 4 schema against valid and malformed records and check the contiguous
76-byte binary plan layout.

```sh
bundle install
bundle exec ruby test/schemas.rb
```

The standalone check uses the JSON Schema validator as a test dependency.
It requires no compiler or sibling repository.

## Change a contract

Update the producer, consumer and schema together. Bump
the corresponding format version for incompatible fields or encoding.
Preserve the previous version's reader while old artifacts are supported.
Regenerate affected plans and browser assets before changing the checked-in
stamp. A change to the Game Boy design also requires fresh checkpoints.

From the [workspace root](../circt-workspace/README.md) with the pinned
CIRCT tools, run `bundle exec rake packages:contracts`.
The integration test in [test/artifacts.rb](test/artifacts.rb) validates
emitted debug and non-debug manifests, source maps, plan headers, shared
vectors and malformed samples.
