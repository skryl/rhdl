# RISC-V RV32 in RHDL (Linux + xv6)

## CPU overview

- `single`: single-cycle core focused on bring-up/debug determinism.
- `pipeline`: 5-stage core for higher-throughput execution.
- Both cores share a common ISA decode/control surface.
- Both cores share a common CSR/privilege model.
- Both cores share a common MMIO device shape (CLINT, PLIC, UART, virtio-blk).
- Linux and xv6 flows use the same runner stack and software artifact layout.
- Core selection is runtime-configurable via `--core single|pipeline`.

## What this page covers

- How to build and run RISC-V programs, xv6, and Linux
- Current CLI defaults and artifact expectations
- Linux source + patch workflow
- Current core/ISA support surface
- Test entry points and web preset integration

## Quick start

Run these commands from the [workspace root](circt.md#set-up-the-workspace).
Prefix `rhdl` commands with `bundle exec` to use the local CLI.

### 0. Install dependencies

```bash
bundle exec rake deps
```

Compiling the RISC-V designs for native IR or RTL simulation requires
the [pinned CIRCT tools](circt.md#install-the-compiler). The dependency
task also installs missing Icarus Verilog, Verilator and Arcilator tools.
Make sure the installed executables are on `PATH`.

### 1. Build native backends

```bash
bundle exec rake native:build
```

### 2. Build software artifacts

```bash
# xv6 artifacts (xv6_kernel.bin + xv6_fs.img)
git submodule update --init --recursive -- examples/riscv/software/xv6
./examples/riscv/software/build_xv6.sh

# Linux kernel + DTB + BusyBox rootfs artifacts
git submodule update --init --recursive -- examples/riscv/software/linux
./examples/riscv/software/build_linux.sh
```

### 3. Run

```bash
# Run a raw RISC-V binary
rhdl examples riscv path/to/program.bin

# Run xv6 (forces UART mode)
rhdl examples riscv --xv6

# Run Linux (forces UART mode; defaults kernel/initramfs/dtb if omitted)
rhdl examples riscv --linux

# Run native RTL via Verilator
rhdl examples riscv --mode verilog --xv6

# Run native RTL via CIRCT/MLIR (Arcilator)
rhdl examples riscv --mode circt --xv6

# Linux also supports HDL modes
rhdl examples riscv --mode verilog --linux
rhdl examples riscv --mode circt --linux
```

## CLI behavior (`rhdl examples riscv`)

`rhdl examples riscv` delegates to `examples/riscv/bin/riscv`.

### Core defaults

- CLI default core: `single`
- Core override: `--core single|pipeline`

### Mode defaults

- Default mode: `--mode ir`
- Default simulator backend in IR mode: `--sim compile`
- Supported modes:
  - `ruby`
  - `ir`
  - `netlist` (currently falls back to `ir` for RISC-V)
  - `verilog` (Verilator RTL runner)
  - `circt` (CIRCT/MLIR Arcilator RTL runner)
- For `--mode verilog` and `--mode circt`, the `--sim` backend option is not used (runner is native RTL).

### xv6 mode

- Enable with `--xv6`
- Forces `--io uart`
- Default artifacts:
  - `examples/riscv/software/bin/xv6_kernel.bin`
  - `examples/riscv/software/bin/xv6_fs.img`
- Optional overrides:
  - `--kernel <path>`
  - `--fs <path>`

### Linux mode

- Enable with `--linux`
- Forces `--io uart`
- Default artifacts (auto-filled if omitted):
  - `--kernel examples/riscv/software/bin/linux_kernel.bin`
  - `--initramfs examples/riscv/software/bin/linux_initramfs.cpio`
  - `--dtb examples/riscv/software/bin/linux_virt.dtb`
- Optional address overrides:
  - `--kernel-addr` (default `0x80400000`)
  - `--initramfs-addr` (default `0x84000000`)
  - `--dtb-addr` (default `0x87f00000`)

### RTL modes (`--mode verilog` / `--mode circt`)

- Both RTL modes currently run the single-cycle core only.
  - Passing `--core pipeline` is automatically overridden to `single` with a warning.
- `--mode verilog` requires Verilator.
- `--mode circt` requires CIRCT tools (`firtool`, `arcilator`) plus native compile/link tools for final shared library generation.
  - On macOS, the Arcilator runner uses `clang`/`clang++` for object compile and linking.
- xv6 and Linux workflows are supported in both RTL modes.

## Software tree layout

- `examples/riscv/software/linux`:
  Linux source submodule (upstream tree)
- `examples/riscv/software/linux_patches`:
  local patch series applied by the Linux build script
- `examples/riscv/software/xv6`:
  xv6 source submodule (upstream tree)
- `examples/riscv/software/bin`:
  generated local artifacts

## Linux workflow

### Source + patches

Linux source is tracked as a submodule at:

- `examples/riscv/software/linux`

Initialize/update:

```bash
git submodule update --init --recursive -- examples/riscv/software/linux
```

xv6 source is tracked as a submodule at:

- `examples/riscv/software/xv6`

Initialize/update:

```bash
git submodule update --init --recursive -- examples/riscv/software/xv6
```

Local Linux changes should be stored as patch files in:

- `examples/riscv/software/linux_patches`

Patch files are applied in deterministic lexicographic order during build.

### Build command

```bash
./examples/riscv/software/build_linux.sh
```

Default behavior:

- cleans Linux source/build outputs (unless `--no-clean`)
- applies local patches from `linux_patches`
- configures kernel from `rv32_defconfig`
- applies the RV32 minimum-size profile (unless `--no-min-profile`)
- builds BusyBox initramfs via Buildroot (unless `--no-rootfs`)
  - default Buildroot profile now uses a prebuilt external rv32g/ilp32d/uClibc-ng toolchain
- auto-detects kernel/Buildroot parallel jobs from available CPU count
- emits kernel, DTB, and initramfs artifacts into `software/bin`

Performance notes (macOS + Lima/Docker):

- `build_linux.sh` now auto-sizes `--jobs` and `--buildroot-jobs` to Docker-visible CPUs.
- if Docker reports fewer CPUs than your host, Linux builds will be slower; increase Lima VM CPUs and restart the instance.
- for iterative kernel work, use `--no-clean` to avoid wiping the tree each run.
- for kernel-only iterations, use `--no-rootfs` to skip Buildroot.
- Buildroot prebuilt toolchain profile uses an `x86_64` Buildroot host by default:
  - default: `BUILDROOT_PLATFORM=linux/amd64`
  - override for native ARM64 hosts if needed with `--buildroot-platform linux/arm64`
- Buildroot now uses a persistent Docker volume (`rhdl-buildroot-<version>`) for incremental rootfs rebuilds.
- to reset Buildroot state, remove that volume: `docker volume rm rhdl-buildroot-<version>`.

Notable outputs:

- `linux_kernel.bin`
- `linux_kernel.elf`
- `linux_kernel.map`
- `linux_kernel.config`
- `linux_virt.dtb`
- `linux_initramfs.cpio`
- `linux_fs.img` (only when enabled by a custom Buildroot defconfig)
- `linux_busybox`
- `linux_rootfs.config`

### Runtime handoff details

Linux loading uses a bootstrap handoff that:

- loads kernel/initramfs/DTB into memory
- patches DTB initrd bounds to match loaded initramfs
- sets entry/boot context and jumps to kernel entry

## xv6 workflow

Build xv6 artifacts:

```bash
git submodule update --init --recursive -- examples/riscv/software/xv6
./examples/riscv/software/build_xv6.sh
```

Outputs:

- `examples/riscv/software/bin/xv6_kernel.bin`
- `examples/riscv/software/bin/xv6_kernel.elf`
- `examples/riscv/software/bin/xv6_kernel.sym`
- `examples/riscv/software/bin/xv6_kernel.asm`
- `examples/riscv/software/bin/xv6_kernel.nm`
- `examples/riscv/software/bin/xv6_fs.img`

Run:

```bash
rhdl examples riscv --xv6
rhdl examples riscv --mode verilog --xv6
rhdl examples riscv --mode circt --xv6
```

Current single-core HDL xv6 milestone timings (local baseline, may vary by machine/toolchain):

- `init: starting sh` around `19.3M` cycles
- shell prompt (`$ `) around `22.5M` cycles

## Current core and ISA surface

### Core options

- `single`: single-cycle implementation
- `pipeline`: 5-stage pipeline implementation

Both share decode/MMIO infrastructure and can run through the native RISC-V runner.

### Supported ISA/extensions (current project surface)

- Base: `RV32I`
- Integer: `M`
- Atomics: `A` + `Zacas` subset (`amocas.w`)
- Compressed: `C` subset
- Float: `F` subset (`flw`, `fsw`, `fmv.x.w`, `fmv.w.x`, `fcsr` interaction)
- Vector: `V` subset (`vsetvli`, `vmv*`, `vadd` subset)
- System/support: `Zicsr`, `Zifencei`, `sfence.vma`
- Additional subsets:
  - `Zawrs` (`wrs.nto`, `wrs.sto`)
  - `Zba` subset (`sh1add`, `sh2add`, `sh3add`)
  - `Zbb` subset (`andn`, `orn`, `xnor`, `min/max`, `minu/maxu`)
  - `Zbkb` subset (`pack`, `packh`)
  - `Zbc` subset (`clmul`, `clmulh`, `clmulr`)
  - `Zicbop`, `Zicbom`, `Zicboz` encodings currently modeled as safe no-ops

## Test entry points

Targeted RISC-V task/CLI tests:

```bash
bundle exec rspec spec/examples/riscv/utilities/tasks/run_task_spec.rb
bundle exec rspec spec/examples/riscv/utilities/tasks/riscv_cli_linux_spec.rb
```

xv6 boot/readiness + shell I/O coverage:

```bash
bundle exec rspec spec/examples/riscv/xv6_readiness_spec.rb
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/riscv/xv6_shell_io_spec.rb
```

Linux compatibility + boot milestones:

```bash
bundle exec rspec spec/examples/riscv/linux_privilege_boot_spec.rb
bundle exec rspec spec/examples/riscv/linux_csr_mmio_compat_spec.rb
bundle exec rspec spec/examples/riscv/linux_mmio_interrupt_spec.rb
bundle exec rspec spec/examples/riscv/linux_boot_milestones_spec.rb
```

Extension-focused coverage:

```bash
bundle exec rspec spec/examples/riscv/rv32c_extension_spec.rb
bundle exec rspec spec/examples/riscv/rv32f_extension_spec.rb
bundle exec rspec spec/examples/riscv/rvv_extension_spec.rb
bundle exec rspec spec/examples/riscv/zba_extension_spec.rb
bundle exec rspec spec/examples/riscv/zbb_extension_spec.rb
bundle exec rspec spec/examples/riscv/zbkb_extension_spec.rb
bundle exec rspec spec/examples/riscv/zbc_extension_spec.rb
bundle exec rspec spec/examples/riscv/zawrs_extension_spec.rb
bundle exec rspec spec/examples/riscv/zacas_extension_spec.rb
bundle exec rspec spec/examples/riscv/zicbo_extension_spec.rb
```

Broader:

```bash
bundle exec rake spec[riscv]
```

## Web simulator integration

RISC-V web presets are generated from:

- `examples/riscv/config.json` (xv6 preset)
- `examples/riscv/config_linux.json` (Linux preset)

Generated preset IDs include:

- `riscv`
- `riscv_linux`

If preset defaults or software artifacts change, regenerate web assets:

```bash
bundle exec rake web:generate
```

## Troubleshooting

- `Error: Linux kernel/initramfs/dtb not found`:
  run `./examples/riscv/software/build_linux.sh` or pass explicit paths.
- `Error: xv6 kernel/fs image not found`:
  run `./examples/riscv/software/build_xv6.sh`.
- `Verilator not available` / missing Verilator build tools:
  use `--mode ir` or install Verilator.
- For missing or mismatched `circt-opt` or `firtool`, run
  `bundle exec rake deps:circt` and check `PATH`. The `--mode circt`
  runner also requires `arcilator`.
- `g++ link failed` in `--mode circt` on macOS:
  update to the current runner (uses `clang`/`clang++`) and rerun `bundle exec rake deps`.
- Linux mode and xv6 mode are mutually exclusive:
  use either `--linux` or `--xv6`, not both.
- For reproducible Linux changes:
  keep source edits as patch files in `examples/riscv/software/linux_patches`, not ad-hoc dirty submodule changes.

---

## Full architecture reference

This section keeps the detailed architecture at the end of the page for design/debug use.

## Architecture overview

The RISC-V example includes two core implementations:

- single-cycle core (`examples/riscv/hdl/cpu.rb`)
- pipelined core (`examples/riscv/hdl/pipeline/cpu.rb`)

Both cores share the same ISA decode/control surface, CSR model, and MMIO platform shape.

## Single-cycle architecture

### Datapath sketch

```text
+-----------------------------------------------------------------------------+
|                         RV32 single-cycle datapath                          |
+-----------------------------------------------------------------------------+
|                                                                             |
|  PC -> IFetch -> Decode -> RegFile -> ALU -> Mem/MMIO -> Writeback         |
|   |       |          |         |        |         |               |         |
|   |       |          |         |        |         |               |         |
|   +-> PC select <----+         +--------+---------+---------------+         |
|        (pc+4/branch/jump/jalr)                                                  |
|                                                                             |
+-----------------------------------------------------------------------------+
```

### Main blocks

| Block | File | Role |
|---|---|---|
| CPU top | `examples/riscv/hdl/cpu.rb` | Integrates decode, execute, CSR, MMIO, control |
| Decoder | `examples/riscv/hdl/decoder.rb` | Instruction decode + control generation |
| ALU | `examples/riscv/hdl/alu.rb` | Integer ALU (+ extension ops) |
| Immediate generator | `examples/riscv/hdl/imm_gen.rb` | I/S/B/U/J immediate construction |
| Integer reg file | `examples/riscv/hdl/register_file.rb` | x0..x31 architectural regs |
| CSR file | `examples/riscv/hdl/csr_file.rb` | privilege/exception/interrupt CSR state |
| Memory model | `examples/riscv/hdl/memory.rb` | instruction/data backing store |
| MMIO devices | `examples/riscv/hdl/{clint,plic,uart,virtio_blk}.rb` | platform devices |

### Debug/state visibility

Core debug signals exposed to runners include:

- `debug_pc`
- `debug_inst`
- `debug_x1`, `debug_x2`, `debug_x10`, `debug_x11`

These are used by CLI debug panels and boot milestone tests.

## 5-stage pipeline architecture

### Pipeline stages

- IF: instruction fetch + next-PC path
- ID: decode + register read + immediate generation
- EX: ALU/branch target/compare
- MEM: load/store + MMIO access
- WB: register writeback

### Pipeline state and glue blocks

| Block | File |
|---|---|
| Pipeline top | `examples/riscv/hdl/pipeline/cpu.rb` |
| IF/ID register | `examples/riscv/hdl/pipeline/if_id_reg.rb` |
| ID/EX register | `examples/riscv/hdl/pipeline/id_ex_reg.rb` |
| EX/MEM register | `examples/riscv/hdl/pipeline/ex_mem_reg.rb` |
| MEM/WB register | `examples/riscv/hdl/pipeline/mem_wb_reg.rb` |
| Pipeline harness | `examples/riscv/hdl/pipeline/ir_harness.rb` |

### Hazard behavior

- forwarding for common RAW dependencies
- stalls for unresolved load-use dependencies
- control redirection/flush for taken branch/jump paths

## Platform and memory/MMIO model

The cores run with a `virt`-style MMIO layout compatible with current Linux/xv6 flows.

Major devices:

- CLINT: timer/software interrupt source
- PLIC: external interrupt routing/claim/complete
- UART 16550-compatible interface for console I/O
- virtio-blk MMIO disk path used by filesystem-based boot flows

The Linux DTB generated by `build_linux.sh` models this platform, including chosen bootargs and initrd bounds.

## Privilege, traps, and virtual memory

Current boot flows rely on:

- machine and supervisor privilege transitions (`mret`, `sret`)
- delegated trap behavior through CSR configuration
- Sv32 path including `satp` programming and `sfence.vma`
- timer/external interrupt handling through CLINT + PLIC

These behaviors are covered by Linux compatibility specs under `spec/examples/riscv/linux_*`.

## Linux boot loading model

`HeadlessRunner#load_linux` (`examples/riscv/utilities/runners/headless_runner.rb`) performs:

- kernel load to configured physical address
- optional initramfs load
- optional DTB load
- DTB patching for initrd bounds
- bootstrap program load and PC handoff into Linux entry path

For pipeline core, compatibility patching adjusts DTB ISA/bootargs for the configured pipeline profile.

## Instruction encoding reference

### Base instruction formats

```text
R-type:  funct7 | rs2 | rs1 | funct3 | rd | opcode
I-type:  imm[11:0] | rs1 | funct3 | rd | opcode
S-type:  imm[11:5] | rs2 | rs1 | funct3 | imm[4:0] | opcode
B-type:  imm[12|10:5] | rs2 | rs1 | funct3 | imm[4:1|11] | opcode
U-type:  imm[31:12] | rd | opcode
J-type:  imm[20|10:1|11|19:12] | rd | opcode
```

### Core base classes

| Class | Examples |
|---|---|
| Integer arithmetic | `add`, `sub`, `addi`, `sll`, `srl`, `sra`, `and`, `or`, `xor` |
| Comparisons | `slt`, `sltu`, `slti`, `sltiu` |
| Loads/stores | `lb/lh/lw/lbu/lhu`, `sb/sh/sw` |
| Control flow | `beq/bne/blt/bge/bltu/bgeu`, `jal`, `jalr` |
| Upper immediates | `lui`, `auipc` |
| System | `ecall`, CSR ops, fence path |

## Extension subsets currently exercised

| Extension | Representative instructions |
|---|---|
| `M` | `mul`, `div`, `rem` families |
| `A` + `Zacas` subset | `lr.w`, `sc.w`, AMO word ops, `amocas.w` |
| `C` subset | mixed-width compressed integer/control-flow set |
| `F` subset | `flw`, `fsw`, `fmv.x.w`, `fmv.w.x` |
| `V` subset | `vsetvli`, `vmv.v.x`, `vmv.s.x`, `vmv.x.s`, `vadd.vv`, `vadd.vx` |
| `Zawrs` | `wrs.nto`, `wrs.sto` |
| `Zba` subset | `sh1add`, `sh2add`, `sh3add` |
| `Zbb` subset | `andn`, `orn`, `xnor`, `min/max`, `minu/maxu` |
| `Zbkb` subset | `pack`, `packh` |
| `Zbc` subset | `clmul`, `clmulh`, `clmulr` |
| `Zicsr` / `Zifencei` | CSR read/write ops, `fence.i` |
| `Zicbop` / `Zicbom` / `Zicboz` | encodings accepted; modeled as safe no-ops in current memory model |

## Runner architecture notes

- CLI runner task: `examples/riscv/utilities/tasks/run_task.rb`
- Headless runner: `examples/riscv/utilities/runners/headless_runner.rb`
- Native backends are expected for Linux/xv6 boot workflows
- Debug pane displays core type and architectural debug registers
- UART interactive mode supports shell interaction used by Linux and xv6 flows
