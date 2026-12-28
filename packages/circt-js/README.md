# CIRCT JavaScript SDK

Two independently packaged Node.js modules share a pinned CIRCT toolchain.

| Package | Interface | Runtime dependency |
| --- | --- | --- |
| [@circt/core](core) | `verify`, `compileMLIR` | `circt-opt` |
| [@circt/sim](sim) | `simulate` | Matching `@circt/core` and `arcilator` |

Use Node.js 20.6+ and put the [firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
distribution's `bin` directory on PATH. Run from this directory.

```sh
npm ci --offline --ignore-scripts
npm test
npm pack --workspaces --ignore-scripts
```

The workspace links the SDK locally. The published package contract pins a
matching version of `@circt/core` for `@circt/sim`. See the
[clocked counter example](../circt-js-examples) for emitting MLIR, verifying
bytecode and reading a trace. Run only trusted inputs in the native JIT.
