# @circt/sim

Run a trusted MLIR testbench using the native Arcilator JIT from Node.js.
This module is part of the
[CIRCT JavaScript SDK](https://github.com/circtio/circt-js), an independent
project unaffiliated with upstream LLVM and CIRCT.

Use Node.js 20 or newer with the [firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
distribution's `circt-opt` and `arcilator` on PATH. This package uses
`@circt/core` to verify input and pass MLIR bytecode to Arcilator.

Run this on Node.js 20.6 or newer in a project with both packages installed. The included
`register.mlir` samples an eight-bit register before and after a rising edge.

```js
import { readFile } from 'node:fs/promises';
import { simulate } from '@circt/sim';

const bench = await readFile(new URL('./register.mlir', import.meta.resolve('@circt/sim')));
const { samples } = await simulate(bench);
console.log(samples); // [{ name: 'q', value: 0n }, { name: 'q', value: 42n }]
```

`simulate(textOrBytes, { entry: 'main', timeoutMs: 30000 })` expects
an MLIR module with a no-argument function and an ARC simulation harness.
The testbench drives ports, steps time and emits samples. Each output line
matching `name = hex` becomes an unsigned bigint sample, in order. Inspect
`stdout` and `stderr` for raw output. The preview limits each Arcilator
stream to 8 MiB. The timeout applies separately to each Arcilator process.

Only run trusted modules and tools. The JIT executes native code with your
account's permissions, and verification does not make untrusted code safe.
This is a Node.js API. It does not run inside a browser. MIT licensed.
