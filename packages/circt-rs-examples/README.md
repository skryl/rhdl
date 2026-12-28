# Rust CIRCT examples

Generate a rising-edge register or a synchronous, active-high reset counter
through the [Rust frontend](../circt-rs/README.md). The executable takes an output path,
an optional positive bit width and a design name. By default it writes
verified bytecode for an eight-bit register.

The examples depend on the exact version of `circt` in the sibling
`circt-rs` directory. With Rust and
[firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
on PATH, run these commands from `packages/circt-rs-examples`.

```sh
cargo test --locked
cargo run --locked -- /tmp/reg8.mlirbc
cargo run --locked -- /tmp/count2.mlirbc 2 counter
circt-opt /tmp/reg8.mlirbc
circt-opt /tmp/count2.mlirbc
```

The generated MLIR bytecode goes directly into the host compiler. The
[runtime conformance test](../circt-runtime/test/conformance.rb)
in [circt-workspace](../circt-workspace/README.md)
verifies the register and shared counter cases across the native Rust engines.
