# Clocked counter frontend

This small JavaScript frontend emits an unsigned HW/Comb/Seq counter with a
synchronous reset. Its source locations point back to the two expressions
in [counter.mjs](counter.mjs). The design stands alone. A separate ARC
testbench resets it, drives a clock and emits one sample per cycle.

Use Node.js 20.6+ and add the [firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
distribution's `bin` directory to PATH. From this directory, install the local
SDK and run five cycles with a two-bit counter.

```sh
npm ci --offline --ignore-scripts
npm test
npm start -- 2 5
```

Expect `1, 2, 3, 0, 1`. The example runs the bytecode through the native
Arcilator JIT, so use trusted input only. The two `file:` dependencies point
to sibling SDK packages. npm installs them as packed dependencies to exercise
their exports without depending on a preexisting SDK workspace installation.

To emit just the design for another backend, run this without installing any dependencies.

```sh
node --input-type=module -e "import { counter } from './counter.mjs'; process.stdout.write(counter(8))"
```

## Workspace conformance

After the local install, run `npm run test:conformance` to compare Arcilator
samples with the [shared counter vectors](../circt-conformance/README.md).
This separate check requires the `circt-conformance/` sibling directory.
