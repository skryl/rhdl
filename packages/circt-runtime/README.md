# CIRCT runtime

This Cargo workspace owns the Rust simulation engines and their common C ABI.
An already lowered model runs without Ruby or an installed CIRCT compiler.
Building a new model requires the pinned host compiler. The host accepts MLIR
text or bytecode and lowers it separately for the selected backend.

## Packages

| Cargo package | Responsibility |
| --- | --- |
| circt-runtime | Rust session with checked port I/O and optional waveform capture |
| circt-plan | RHDP payload, version, model ID and checksum validation |
| circt-ffi | Dynamic loading, native context lifetime and error ownership |
| circt-trace | VCD tracing and streaming |
| circt-interpreter | Interpreter shared library named ir_interpreter |
| circt-jit | Cranelift shared library named ir_jit |
| circt-compiler | Code generator, compiler and shared library named ir_compiler |
| circt-gates | Gate evaluator with selectable interpreter, JIT and compiler |
| circt-wasm | WebAssembly interpreter with the browser ABI |

The source in `ir/` and `netlist/` belongs to this workspace. Its six legacy
Cargo manifests are intentionally excluded from the workspace so existing
Ruby and browser builds retain their own lockfiles, artifact names and target
directories. The workspace manifests compile those same files. The monorepo
links the compatibility paths to these sources. The Ruby gem builders expand
the links into regular files using `ruby_sources.rb`. Packages in this workspace
are private until an independent distribution is prepared.

## Local checks

Use Rust stable. From the workspace directory, the first two commands test the
engines and generate their shared libraries. Use each gate feature separately
because the evaluators export the same symbols.

```sh
cargo test --locked --workspace
cargo build --locked --workspace
cargo test --locked -p circt-gates --features jit
cargo test --locked -p circt-gates --features compiler
cargo run --locked --example check -- target/debug/libir_interpreter.so
cargo run --locked --example check -- target/debug/libir_jit.so
cargo run --locked --example check -- --compile target/debug/libir_compiler.so
```

These examples use Linux library names. On macOS use a dylib suffix. Supply
only trusted native libraries with the matching IR ABI. The example uses
`test/register.rhdp`, an eight-bit register lowered by the Ruby compiler.
The Rust API checks integrity and can check an expected model ID. Neither
check establishes the origin of a model. Compile and execute trusted inputs.

The AOT path accepts generated code for one specific model.

```sh
cargo run --locked -p circt-compiler --bin aot_codegen -- test/register.rhdp "$PWD/target/register.rs"
RHDL_AOT_SOURCE="$PWD/target/register.rs" cargo build --locked -p circt-compiler --lib --features aot
cargo run --locked --example check -- target/debug/libir_compiler.so
```

With the pinned Rust toolchain and wasm32 target installed, Node can exercise
the same register fixture using the standalone WebAssembly build.

```sh
cargo +1.100.1 build --locked -p circt-wasm --release --target wasm32-unknown-unknown
node test/wasm.mjs target/wasm32-unknown-unknown/release/circt_wasm.wasm
```

Pass the browser's ir_interpreter.wasm as an optional second argument to
compare the full export list.

## Cross-package checks

From the monorepo root, validate the linked source inventory, regenerate the
fixture in a scratch file, and run the Rust frontend through the Ruby host
and Rust runtime. The conformance check verifies the model ID, clock behavior
and trace for the register and the shared counter cases. Omit `--all` to use
the interpreter only.

```sh
ruby packages/circt-runtime/test/layout.rb
ruby -Ilib packages/circt-runtime/test/emit_plan.rb /tmp/register.rhdp
cmp /tmp/register.rhdp packages/circt-runtime/test/register.rhdp
ruby -Ilib packages/circt-runtime/test/conformance.rb --all
```
