# CIRCT verifier for Node.js

Verify hardware MLIR in JavaScript or TypeScript and save bytecode. This module
is part of the [CIRCT JavaScript SDK](https://github.com/circtio/circt-js),
an independent project unaffiliated with upstream LLVM and CIRCT.

Use Node.js 20 or newer. Install [firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0)
and add its `bin` directory to `PATH`. The package uses a local compiler
process and requires no npm dependencies.

```js
import { compileMLIR, verify } from '@circt/core';
import { writeFile } from 'node:fs/promises';

const mlir = 'hw.module @Identity(in %a: i8, out y: i8) { hw.output %a : i8 }';
const bytes = await compileMLIR(mlir);
await verify(bytes);
await writeFile('identity.mlirbc', bytes);
```

Both functions accept text or a Uint8Array. Invalid MLIR rejects with
`InvalidModule` containing the compiler diagnostic. A missing executable
raises a process error. The API is experimental. MIT licensed.
