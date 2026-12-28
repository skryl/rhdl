# CIRCT JavaScript SDK

Check hardware MLIR, emit bytecode and run an ARC testbench from Node.js.
This SDK contains two npm workspaces.

| Package | Interface | Runtime dependency |
| --- | --- | --- |
| [@circt/core](core) | `verify`, `compileMLIR` | `circt-opt` |
| [@circt/sim](sim) | `simulate` | Matching `@circt/core` and `arcilator` |

## Test the SDK

Use Node.js 20.6 or later. Add the [firtool-1.143.0 distribution](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
to `PATH` so both `circt-opt` and `arcilator` resolve to that release.
With the shared Linux distribution, also put its `lib` directory on
`LD_LIBRARY_PATH`. Use the SDK independently from
[its repository](https://github.com/circtio/circt-js) or the `packages/circt-js`
directory of this checkout. Run the following commands from the SDK directory.

```sh
npm ci --offline --ignore-scripts
npm test
npm pack --workspaces --ignore-scripts
```

The workspace links the SDK locally. The package manifest pins the
matching version of `@circt/core` for `@circt/sim`. The JIT executes
native code, so run only trusted designs and tools.

The [clocked counter frontend](../circt-js-examples) emits hardware MLIR,
drives a clock and reads a trace. See the [workspace](../circt-workspace)
and [CIRCT guide](../circt-docs/docs/circt.md) for integration checks.
