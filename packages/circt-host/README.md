# CIRCT host

Two standalone C++17 executables read hardware MLIR. They use a subprocess
boundary to keep compiler libraries separate from the simulator.

| Executable | Work |
| --- | --- |
| `circt-host` | Inspect typed definitions, select modules, link wrappers and prepare designs for synthesis or simulation |
| `circt-host-import` | Add the conversion libraries for `materialize-initializers` and `lower-scf` |

## Build and test

Install CMake 3.20 or newer, a C++17 compiler, Python 3 and the shared-library
distribution of [firtool-1.143.0](https://github.com/llvm/circt/releases/tag/firtool-1.143.0).
Put its bin directory on PATH or supply `-DCIRCT_ROOT=/path/to/firtool-1.143.0`
when configuring. The build checks the release, C API headers and libraries.
No LLVM source tree is required.

Run the following commands from this package directory.

```sh
cmake -S . -B build
cmake --build build --parallel 2
ctest --test-dir build --output-on-failure
```

The smoke test uses the Python standard library. It compiles a register to
bytecode, selects its module, checks the typed ports, operands and source
location, then exercises SCF conversion in the import process. Set
`-DBUILD_TESTING=OFF` to build without Python.

Optionally install both commands with `cmake --install build --prefix /path/to/install`.
The binaries refer to the shared libraries under the selected CIRCT prefix.
Keep that toolchain available at its configured path.

## Use the reader

The executables take MLIR text or bytecode on standard input. For example,
project a module back to verified assembly.

```sh
echo 'hw.module @Pass(in %d: i8, out q: i8) { hw.output %d : i8 }' |
  circt-opt --emit-bytecode | build/circt-host project Pass
```

The `inspect` command writes binary `RHDL-CAPI-4` records. These describe a
verified module for the host adapter and include value IDs, widths and source
origins. The simulation backend creates its own executable model.

The [Ruby adapter in circt-core](../circt-rb/gems/circt-core)
builds and caches these same sources on demand. This standalone build does
not change the adapter or its cache.
