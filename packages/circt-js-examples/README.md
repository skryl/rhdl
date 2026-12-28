# Clocked counter frontend

This JavaScript example emits an unsigned HW/Comb/Seq counter with a
synchronous reset. The design's source locations refer to the expressions
in [counter.mjs](counter.mjs). The ARC testbench resets the counter,
drives a clock and emits one sample per rising edge.

## Run the example

Use Node.js 20.6 or later. Put the [firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
distribution's `bin` directory on `PATH`. With the shared Linux distribution,
also add its `lib` directory to `LD_LIBRARY_PATH`. The [SDK](../circt-js) is already a sibling
of this example in the [workspace](../circt-workspace). From the workspace
root, run the following commands.

```sh
cd packages/circt-js-examples
npm ci --offline --ignore-scripts
npm test
npm start -- 2 5
```

Expect `1, 2, 3, 0, 1`. The example runs the bytecode through the native
Arcilator JIT, so use trusted input only. npm installs both `file:`
dependencies from the SDK checkout as packed dependencies. Repeat
`npm ci` to pick up SDK edits.

To emit just the design for another backend, run this inside the examples
checkout. The emitter needs only Node.js.

```sh
node --input-type=module -e "import { counter } from './counter.mjs'; process.stdout.write(counter(8))"
```

## Shared counter checks

After installing dependencies, run `npm run test:conformance` here to
compare Arcilator output with [shared counter vectors](../circt-conformance).
This additional check reads `../circt-conformance/counter.json`.
