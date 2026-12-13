# Verified CIRCT design and consumer cutover

**Status** In Progress, 2026-12-12

## Context and goals

At `002c650`, the default suite passed but the branch review found 18
failing checks, including repeated native backend failures. A design compiled
through MLIR could give a different result from its flattened JSON. Establish
one verified elaboration for DSL and imported HDL, require the pinned CIRCT
release when compiling, preserve tool-free execution of compiled payloads
and pure Ruby simulation, and ship tested web binaries.

## Non-goals

Rewriting native execution engines, embedding LLVM in the browser, implementing
unrelated pending hardware features, publishing a release or merging the PR.

## Phased plan and exit criteria

- [x] **Correctness.** Reproduce signedness loss, two-state predicate parsing,
  omitted defaults, conflicting specializations, port collisions, wide I/O
  truncation and zero-file CLI success. Compare independent expected vectors,
  native execution and generated Verilog. All focused checks must pass.
- [x] **Consumers.** Reproduce WASM payload rejection, empty web metadata,
  stale runner APIs and six duplicate assets. Consolidate native normalization,
  migrate consumers, rebuild the checked-in binaries from current fixtures
  and test creation and execution. Require clean hygiene and web checks.
- [x] **Canonical compilation.** Demonstrate bypasses with focused regressions.
  Introduce a verified design, unify hierarchy and lowering, preserve typed
  views for existing callers, retire redundant paths and bound cache use.
  Require equivalent traces and fresh regeneration alongside source reuse.
- [ ] **Final verification.** Run the full local default suite, opt-in checks,
  native tests, web and example checks, external reproduction and GitHub CI.
  Record any unavailable hardware separately and close this checklist only
  after verifying the resulting revision.

## Acceptance and risks

Require existing and new regression tests to pass with real tools. Verify
signed boundaries, wide buses, defaults, clocks, memory, parameterized modules
and import round-trips. Test both fresh and cached artifacts. Compare cold
and warm compilation, peak memory, output sizes and execution against the
baseline. Investigate regressions above 10%. Check that missing tools produce
diagnostics and that verified compiled payloads remain runnable without CIRCT.
Large designs risk excessive serialization and memory use. Retain sharing,
streaming serialization and bounded immutable caches. Web artifacts risk
drifting from their inputs. Check content hashes as well as actual simulation.

## Verification notes

- **Correctness** — The initial focused run reproduced 17 failures. After
  the fixes, 324 CIRCT, simulator input, netlist and CLI checks passed.
  The 30 CLI generation and export tests also passed, including a full
  library and example export. Standalone export wrote 66 Verilog files.
- **Consumers** — All 33 native Rust unit tests passed. Disk boot reached
  the reference Karateka bytes and a running CPU in RAM through the real
  Apple II controller. The reference snapshot took 170.6 million cycles,
  so the stress test now allows 30 minutes on shared runners.
- **Canonical compilation** — The 288 gate-level checks passed with
  generic typed lowering. A separate sibling-port regression reproduced
  the missing 8-bit CPU stack flags and now passes in all three paths.
- **Clock and memory parity** — The first derived-clock and initialized-ROM
  run failed 8 of 18 cases. All 18 now pass through both MLIR and JSON, with
  one edge schedule across the three native backends. The wider design gate
  passed 78 tests, including jump, stack, program load and memory regressions.
- **HDL consumers** — The native RISC-V runners diverged on instruction 431
  because kernel literals were missing in the data view. Both now match the
  compiler through 5,000 instructions, boot xv6 and execute a UART echo.
- **Verified design** — All 20 standalone branch review checks now pass.
  The reproduction verifies and exports 57 library components, compares
  signed instructions, wide I/O, defaults and mixed-width specializations,
  and opens the CPU payload in both checked-in WASM engines.
- **Web** — Rebuilt the interpreter, five AOT compilers and four HDL
  simulators. The verification task exercises every binary and checks
  fresh design, wrapper and Rust hashes. The 416 web unit tests, all 18 real
  browser scenarios, TypeScript, hygiene and the production package checks
  passed. CI now verifies the checked-in artifacts and deployment hashes.
- **Import** — Compared all 75 Game Boy source components to independently
  regenerated mixed sources and a fresh raised hierarchy. All 29 import
  and roundtrip checks passed. The disk loader now evaluates each file once.
- **Native** — Built and checked all seven extensions. All 40 native CIRCT
  unit tests and 83 focused array, memory and execution checks passed. JSON
  and MLIR use the same native graph and clock schedule. Both the scalar and
  pipeline RISC-V models reached an xv6 UART shell in all four tested modes.
  The extra 16 Linux compiler checks passed with `RHDL_LINUX_INCLUDE_COMPILER=1`.
- **Shift boundaries** — A check against Ruby integers found that the Rust
  compiler clipped a shift by 128 to 127, clipped 256 to 255 and ignored high
  words of a wide shift count. Three of nine new regression cases failed.
  After correcting the emitted code, all nine passed through MLIR and JSON.
  The wider run passed 169 tests. Independent vectors checked 105,294 native
  arithmetic results across 18 widths from 2 to 512 bits. All matched.
- **Packaging** — Built and unpacked a gem outside the source directory.
  The unpacked CLI exported Counter, `circt-opt` accepted its MLIR and the
  unpacked library emitted a native runtime payload.
- **Static bundle** — A browser run following the server tests exposed
  repeated 404s for the development reload endpoint. The server now adds
  the script to index responses only. All 80 Rake interface examples passed.
  A live server check covered GET, HEAD, assets and isolation headers. The
  static index checksum was stable across the tests and three consecutive
  browser runs passed the memory and console assertions.
- **Native HDL trace** — SPARC64 initially lost the high word of a
  Wishbone input and returned zero when reading by index. Both hardware
  simulators now preserve all 64 bits through named I/O, indexed I/O and VCD.
  Both full-chip trace tests and 213 runner, ABI and trace tests passed.
  Four injected incorrect results with empty traces reproduced a gap in
  parity checks. All four now fail on the independent mailbox expectation.
