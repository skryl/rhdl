# SPARC64 dual-core guest execution

**Status** Completed 2026-12-27

## Context

W1 `s1_top` instantiates `sparc_0` and `sparc_1` with distinct
`const_cpuid` values and separate PCX/CPX interfaces on `os2wb_dual`.
The fast-boot patch starts strand zero. The bridge also wakes core 0
through the OpenSPARC power-on reset vector. Before this change, the
host loaded the boot branch table at the low DRAM aliases and legacy
flash base. The first staged Verilator probe with the entry election
removed found only core 1 running. Core 0 read zero at the physical
reset vector 0xFFF0000020 and repeatedly fetched the trap at
0xFFF0000040. The only ASR26 witness was 0x110080000401, strand 4.
One successful LDSTUB was sufficient for the previous runner to report a
parked secondary, which hid the missing participant.

A temporary reset-vector jump to the guest yielded independent ASR26
stores of 0x110080000001 at cycle 685 and 0x110080000401 at cycle 1140.
The IFU formats the core ID in bits 13:10 and thread in bits 9:8. The
high Wishbone address tags identify request regions and are unsuitable
for inferring the core. Native flash previously indexed a contiguous
vector relative to 0x3FFFFC000, which made the reset-vector load unsafe.

## Goals and non-goals

- Boot both physical cores through firmware on the existing W1 fast-boot RTL.
- Keep the three existing benchmarks single-entry. Require positive evidence
  from the parked secondary.
- Add an opt-in two-core guest with non-overlapping work, exchange of partial
  results through RAM and a single final mailbox publication.
- Test the guest on staged RTL and the raised RHDL hierarchy, including
  normalized MLIR, generated Verilog and both native IR inputs.
- Leave the reference tree, patch set and simulator's scheduling policy
  untouched. Additional strands, OS boot and CPU performance tuning are
  outside this effort.

## Phases and exit criteria

1. **Reach both reset paths.** Red reproduces the missing reset vector
   above and checks high sparse flash, reset image and loader contracts.
   Green loads a real jump at the W1 reset vector in every runner and
   stores native flash sparsely. Check both full-system runtime JSON
   inputs for transient memory pressure during native initialization.
   Exit requires both boot paths to reach DRAM without unintended
   writes or a dense allocation, and the same typed operations after
   reducing parser memory use.
2. **Qualify single-entry parking.** Red demonstrates the false-positive
   park on a lone LDSTUB. Green records guest strand evidence for the
   losing contender. Exit requires a single claimant, a real parked peer,
   rejection of incomplete or contradictory traces and preserved results
   on existing programs.
3. **Run a dual-core guest.** Red requests an opt-in program and checks
   its identity, communication and completion protocol. Green uses the
   two hardware strand IDs for separate useful computations and an
   exchange of both answers before completion. Exit requires a
   deterministic expected value, ordered publications, no faults and
   no timeout, with failures for a missing or aliased participant.
4. **Repeat parity and regression checks.** Red captures the absent
   end-to-end multicore gate. Green runs executable opt-in integration
   checks for identical firmware across all available artifacts, compares
   Wishbone transactions and documents the commands. Exit requires the
   focused suite, single-entry regression and parity matrix to pass.

## Acceptance criteria

The workload must depend on both physical cores. Shared RAM, guest IDs,
peer reads, exact partials, the combined result and the sole success
write must agree with an independent oracle. No host code can manufacture
a peer, a transaction, or the expected answer. Single-core benchmarks
must retain their expected values and default selection.

The guest uses big-endian stores to separate slots at `0x1040` and
`0x1060`. Loading a new image clears `0x1000` through `0x107f` and
resets the hardware. The cycle counter includes four reset clocks.
Arcilator initializes its model before those clocks. Acknowledgments
have zero-based cycle numbers, so the final store must occur at
`cycles - 1` even if a batch requested many more cycles.

## Risks and mitigations

- High flash addresses can exhaust memory. Use sparse storage and test
  low and high mappings with the same low address bits.
- False-positive completion can hide one stopped core. Require the
  second identity and peer exchanges, and exercise negative cases.
- Full-chip generation is expensive. Reuse immutable artifacts while
  keeping image revisions distinct and heavy checks opt-in.

## Implementation checklist

- [x] Boot paths and sparse native flash
- [x] Native parser memory and typed-operation equivalence
- [x] Single-entry parking evidence
- [x] Cooperative dual-core guest
- [x] Runtime parity, regression gates and documentation

## Reproduction

Follow the [SPARC64 setup and runnable guest](../examples/sparc64/README.md).
Build the native extensions at this revision before running the full suite.
All commands run from the repository root.

```bash
bundle exec rspec spec/examples/sparc64/runners/{arcilator_runner,headless_runner,ir_runner,multicore,program_image_builder,verilator_runner}_spec.rb
cargo test --manifest-path lib/rhdl/sim/native/ir/ir_interpreter/Cargo.toml --lib sparc64_
cargo test --manifest-path lib/rhdl/sim/native/ir/ir_interpreter/Cargo.toml --lib
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/sparc64/integration/multicore_spec.rb
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/sparc64
```

## Execution record

- **Power-on reset.** Three focused Ruby image/loader examples failed
  before the new PROM mapping. All five focused examples passed after
  assembly and loader changes, including rejection of a stale native
  library. The 64-byte image retains the low branch table at offsets
  0 through 15. At offset 32 it now has an absolute SETHI/JMPL and NOP
  delay slot targeting 0x10000. Both HDL loaders install the bytes at
  0x3FFFFC000 and 0xFFF0000000. The native loader writes only to the
  legacy base and verifies the physical alias by reading it back. A stale
  library cannot receive the large physical load offset.
- **Native memory.** The focused Rust regression initially read zero at
  the hardware reset PC. The W1 slave-1 address decode leaves 23 offset
  bits. Native ROM now uses sparse bytes and aliases the half-open interval
  `[0xFFF0000000, 0xFFF0800000)` to the ABI base. Request tags are stripped.
  Bytes outside that window remain independent. Unpopulated mapped bytes
  read as zero, an empty byte select is reported as unmapped by the
  memory helper and writes into flash fail. The isolated interpreter test passed
  on 64-bit Linux with the low address, tagged alias and high sparse load.
- **Parking.** A staged single-entry run now observes the first lock
  read/write at 557/563, the owner ASR26 at 698, the losing transaction
  at 1055/1061 and the secondary's parking delay-slot store at 1274.
  The nominal Game of Life value of 2 followed at completion cycle 1860.
  The trace checker rejects a lone claimant and forged duplicate IDs.
- **Dual guest.** The catalog, core-count and cache-isolation examples
  all failed before the opt-in program existed. The first hardware run
  confirmed the strands separately published partials 87 and 940, each
  read the other's value, and both published 1027.
- **Sequential use.** Reloading Game of Life originally returned the
  previous mailbox success at zero cycles, with no trace. Clearing the
  mailbox and shared slots exposed a second problem. A warm secondary
  retained an inactive ASR26, both strands used slot zero and the
  reduction timed out at 20,000 cycles. The HDL wrappers now restore
  the power-on model state on reset and the guest checks the active bit.

## Native runtime memory

The Ruby-only S1 proof retained over 2.5 GiB while compiling. The native
JSON reader held an entire expression pool while constructing a second
normalized pool and cloned arrays of statements. After validating all
references, the revised reader replaces pool entries in place, moves
module fields out of the parsed object and borrows nested arrays. The
operation order, expression indices and validation rules stay the same.

Two optimized standalone builds of the shared Rust `parse_module`
path used the same serde dependencies on 64-bit Linux. Each measurement
ran in a fresh process, one at a time. The figures include reading the
input and serializing the complete prepared graph for comparison. CPU
time combines user and system time. Peak resident memory comes from
`wait4`. These measurements exclude simulator construction, Rust code
generation, compilation and guest execution.

| S1 runtime JSON | Peak KiB before | Peak KiB after | Reduction | CPU seconds before | CPU seconds after |
| --- | ---: | ---: | ---: | ---: | ---: |
| Imported, 47,643,028 bytes | 1,396,724 | 762,344 | 45.4% | 5.830 | 3.627 |
| Raised, 84,633,940 bytes | 2,301,044 | 1,249,940 | 45.7% | 8.376 | 6.436 |

Each full typed graph's debug output had the same SHA-256 digest before
and after the change. The imported graph had 187,908 expressions and
86,298 assignments. The raised graph had 308,371 expressions and
143,816 assignments. Each retained 6,973 registers, 6,973 processes
and 398 memories. Ten additional fixtures produced identical results
or validation errors for nested conditionals, concatenation, omitted
arrays, malformed pools and invalid or cyclic references. All seven
unit tests bundled with the isolated parser, array and value modules
passed. The full-chip parity gates below separately check runtime behavior.

## Repeatable builds

An interrupted `llvm-objcopy` originally allowed the next dual-core run
to read an incomplete binary. The builder now locks each image directory
and publishes each binary only after a successful copy. A regression
injects a failed copy and verifies recovery of the eight guest operands.

Concurrent parity jobs can share a full-chip Arcilator build directory.
A second file handle originally acquired the build lock while the first
runner was checking the cache. The runner now takes an exclusive lock
before the freshness check and holds it through loading the library.
The regression verifies exclusion during both operations and release
after loading.

An open Verilog source reader originally saw new bytes from a concurrent
export. Generated Verilog and C++ wrapper files now use the shared
`AtomicFile` helper before compilation. The regression checks that an
active reader keeps the prior file, new readers get the new one and an
unchanged export preserves the existing file.

The clean staged-Verilator build produced 105 C++ objects and a shared
runner with no duplicate archive members. An earlier inspection using
`make -n` on the live generated Makefile appended archive dependency
lists in Verilator 5.032 and caused a linker failure. The regular
object-directory cleanup removed the scratch files on retry. Both
staged replay and missing-peer tests then passed on this production
library. The direct smoke test now uses that same digest-checked RTL
cache and a private firmware image, and verifies the reset-vector
instruction bytes and both Wishbone byte masks. It passed with the
original 1,500-cycle guest budget.

## Runtime matrix

Every candidate is checked against the workload oracle and the staged
Verilator trace, including cycle, operation, address, byte enables and
acknowledged read/write data. Each candidate also returns to single-entry
Game of Life on the same instance.

| Artifact | Source and simulator | Dual-core validation |
| --- | --- | --- |
| `:staged_verilog_verilator` | Staged W1 RTL and Verilator | Passed baseline and negative controls |
| `:staged_verilog_arcilator` | Staged W1 RTL through CIRCT and Arcilator | Matched 835 events and passed replay |
| `:rhdl_mlir_arcilator` | Fresh RHDL-generated normalized MLIR and Arcilator | Matched 835 events and passed replay |
| `:rhdl_verilog_verilator` | Re-elaborated RHDL hierarchy exported to Verilog and run on Verilator | Matched 835 events and passed replay |
| `:imported_ir_compiler` | Native compiler consuming the runtime payload from HDL import | Matched 835 events and passed replay |
| `:rhdl_ir_compiler` | Native compiler consuming a fresh elaboration from the 490 generated Ruby modules alone | Matched 835 events and passed replay |

The last path excludes staged RTL, MLIR artifacts, the original import
report and any prebuilt runtime JSON from its input directory. The
elaboration must report generated sources for every module.

After the CIRCT fixes for multibit selectors, memory enables and explicit
top selection, a clean import produced the same 490 Ruby files. A second
export from a directory containing just those files reproduced the
normalized MLIR byte for byte. Its SHA-256 differs from the original
import. The native runs likewise exercised two distinct payloads.

| S1 artifact | Bytes | SHA-256 |
| --- | ---: | --- |
| Original import MLIR | 5,134,954 | `860da384862d3f31deb064da671b3ebcacff7c8efc16752d8d51c4d43ee2ef19` |
| Re-elaborated MLIR | 11,804,486 | `28750ea809839ac08184c8955abac4d2f1603b9fd035220f084ec1c0340eefd0` |
| Re-elaborated Verilog | 2,966,901 | `15a914d0b50e678de7849f77acd507578556bf704a3310e0150aa43c46ab332f` |
| Original runtime JSON | 47,643,028 | `5615c71bb9deac49567e19e4c67877aad8e65e09464546afbf32677b2a07de12` |
| Re-elaborated runtime JSON | 84,633,940 | `9075d9977037508be9df42742865e7c246d861e4998ea1151267f0f4543438ca` |

Two independent runs loaded the same four guests in sequence, once on
staged Verilator and once on the native compiler with the Ruby-only
design. Their complete serialized Wishbone traces matched byte for
byte across 11,620 acknowledgments. None of these runs timed out or
accessed unmapped memory. The single-entry programs all showed both
the lock claim and the distinct parked strand.

| Guest | Cycles | Acknowledgments | Result |
| --- | ---: | ---: | ---: |
| `dual_core_sum_squares` | 3,663 | 835 | 1,027 |
| `prime_sieve` | 38,894 | 9,572 | 160 |
| `mandelbrot` | 3,635 | 823 | 65,520 |
| `game_of_life` | 1,860 | 390 | 2 |

The staged Verilator build with four host simulation threads also
returned 1,027 in 3,663 cycles. This changes the host scheduler only.
The default and four-thread builds both returned 160 on the prime
sieve with a parked secondary, no timeout and no unmapped accesses.
On the shared Linux host the default run took 15.79 seconds. The
four-thread run took 110.83 seconds, including time spent with three
workers assigned to one CPU before separating their affinities. These
numbers describe a correctness check under load.

The focused runner, image and multicore firmware checks passed
(66 examples), as did all 18 Arcilator checks including a cold build.
All 37 integration examples passed without skips. A focused sweep
covered 32, the shared suite covered the four generated Verilog
comparisons and a dedicated invocation checked the four-thread
benchmark. This avoided concurrent full-chip builds. The shared
suite also passed all eight dual-core cases and all 12 single-entry
parity comparisons.

Changing only the secondary's last input from 19 to 20 changes the
reduction to 1,066 and produces the failure status. No peer writes are
inserted by the host.

Two separate tests replace one reset vector at a time with a spin loop
while leaving the rest of the PROM and DRAM image unchanged. Stopping
core 0 at offset 32 leaves only strand 4 polling after publishing 940.
Stopping core 1 at offset zero leaves only strand 0 polling after
publishing 87. Both runs reached the 5,000-cycle limit with no faults,
no reduction and both mailbox words zero.

The final staged guest, including the active-strand check, completed in
3,663 cycles with 835 acknowledged transactions, no unmapped accesses
and no timeout. The ASR26 witnesses arrived at cycles 877 and 1448,
the partials at 2007 and 2724, and the reductions at 2927 and 2998.
The value and sole success write were acknowledged at 3271 and 3662.
The documented Ruby command returned 1,027 in 3,663 cycles with no
timeout or fault on the raised Arcilator path. Its actual MLIR input
matched the independently regenerated MLIR digest in the table above.

An early cold W1 import hit the import-loader test's 480-second limit
under CPU contention. The import-loader test passed in the coordinated
suite on December 27.
