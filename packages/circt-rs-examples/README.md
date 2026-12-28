# Rust CIRCT examples

Generate a rising-edge register or a synchronous, active-high reset counter
through the sibling circt-rs frontend. The executable takes an output path,
an optional positive bit width and a design name. By default it writes
verified bytecode for an eight-bit register.

With circt-opt from firtool-1.143.0 on PATH, run from this package directory.

```sh
cargo test --locked
cargo run --locked -- /tmp/reg8.mlirbc
cargo run --locked -- /tmp/count2.mlirbc 2 counter
circt-opt /tmp/reg8.mlirbc
circt-opt /tmp/count2.mlirbc
```

The generated MLIR bytecode goes directly into the host compiler. The
monorepo's `packages/circt-runtime/test/conformance.rb` verifies the register
and the shared counter cases across the native Rust engines.
