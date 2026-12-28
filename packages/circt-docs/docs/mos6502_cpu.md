# MOS 6502 CPU Implementation

The `examples/mos6502/` directory in [the RHDL workspace](circt.md#set-up-the-workspace) contains a complete behavior simulation of the MOS 6502 microprocessor, including all official instructions, addressing modes, a two-pass assembler, and multiple simulation backends.

## Architecture Overview

The implementation follows the actual 6502 architecture with these components:

```
┌─────────────────────────────────────────────────────────────┐
│                        MOS6502::CPU                         │
├─────────────────────────────────────────────────────────────┤
│  ┌─────────────────────────────────────────────────────┐    │
│  │                     Datapath                         │    │
│  │  ┌─────────────────────────────────────────────────┐│    │
│  │  │           Registers                             ││    │
│  │  │  ┌─────────┐  ┌─────────┐  ┌─────────────────┐ ││    │
│  │  │  │ A (8b)  │  │ X (8b)  │  │ Y (8b)          │ ││    │
│  │  │  └─────────┘  └─────────┘  └─────────────────┘ ││    │
│  │  │  ┌─────────┐  ┌─────────┐  ┌─────────────────┐ ││    │
│  │  │  │ PC(16b) │  │ SP (8b) │  │ Status (8b)     │ ││    │
│  │  │  └─────────┘  └─────────┘  │ N V - B D I Z C │ ││    │
│  │  │                            └─────────────────┘ ││    │
│  │  └─────────────────────────────────────────────────┘│    │
│  │  ┌─────────────────────────────────────────────────┐│    │
│  │  │                    ALU                          ││    │
│  │  │  14 Operations: ADC, SBC, AND, ORA, EOR,       ││    │
│  │  │  ASL, LSR, ROL, ROR, INC, DEC, CMP, BIT, TST   ││    │
│  │  └─────────────────────────────────────────────────┘│    │
│  │  ┌─────────────────────────────────────────────────┐│    │
│  │  │             Address Generator                   ││    │
│  │  │  13 Addressing Modes                           ││    │
│  │  └─────────────────────────────────────────────────┘│    │
│  └─────────────────────────────────────────────────────┘    │
│                                                             │
│  ┌────────────────────────────────────────────────────┐    │
│  │              Control Unit (26 States)              │    │
│  │  RESET → FETCH → DECODE → EXECUTE → WRITE...      │    │
│  └────────────────────────────────────────────────────┘    │
│                                                             │
│  ┌────────────────────────────────────────────────────┐    │
│  │           Instruction Decoder (151 opcodes)        │    │
│  └────────────────────────────────────────────────────┘    │
└─────────────────────────────────────────────────────────────┘
                              │
                              ▼
                    ┌─────────────────┐
                    │     Memory      │
                    │   64KB (RAM/ROM)│
                    └─────────────────┘
```

## Components

### CPU (`hdl/cpu.rb`)

The main CPU class integrates the datapath and memory into a complete system.

**Features:**
- Clock-cycle accurate simulation
- Reset sequence with vector fetch
- Breakpoint support
- Register accessors (A, X, Y, SP, PC, P)
- Status flag accessors (N, V, B, D, I, Z, C)
- Disassembler for debugging

**Usage:**
```ruby
require 'rhdl'
require_relative 'examples/mos6502/hdl/harness'

cpu = RHDL::Examples::MOS6502::Harness.new
cpu.assemble_and_load(<<~'ASM', 0x8000)
  LDA #$42
  STA $00
  BRK
ASM
cpu.run(2)
p cpu.read_mem(0)  # => 66
```

### ALU (`hdl/alu.rb`)

Full arithmetic logic unit supporting all 6502 operations.

**Operations (14 total):**
| Code | Mnemonic | Description | Flags Affected |
|------|----------|-------------|----------------|
| 0x00 | ADC | Add with carry | N, V, Z, C |
| 0x01 | SBC | Subtract with borrow | N, V, Z, C |
| 0x02 | AND | Bitwise AND | N, Z |
| 0x03 | ORA | Bitwise OR | N, Z |
| 0x04 | EOR | Bitwise XOR | N, Z |
| 0x05 | ASL | Arithmetic shift left | N, Z, C |
| 0x06 | LSR | Logical shift right | N, Z, C |
| 0x07 | ROL | Rotate left through carry | N, Z, C |
| 0x08 | ROR | Rotate right through carry | N, Z, C |
| 0x09 | INC | Increment | N, Z |
| 0x0A | DEC | Decrement | N, Z |
| 0x0B | CMP | Compare (flags only) | N, Z, C |
| 0x0C | BIT | Bit test | N, V, Z |
| 0x0D | TST | Pass through (for transfers) | N, Z |

**BCD Mode:** Full decimal mode support for ADC and SBC operations, matching hardware behavior including the infamous BCD flags behavior.

### Control Unit (`hdl/control_unit.rb`)

State machine that sequences instruction execution with 26 distinct states.

**States:**
| State | Code | Description |
|-------|------|-------------|
| `RESET` | 0x00 | Reset sequence |
| `FETCH` | 0x01 | Fetch opcode from memory |
| `DECODE` | 0x02 | Decode instruction |
| `FETCH_OP1` | 0x03 | Fetch first operand byte |
| `FETCH_OP2` | 0x04 | Fetch second operand byte |
| `ADDR_LO` | 0x05 | Fetch indirect address low byte |
| `ADDR_HI` | 0x06 | Fetch indirect address high byte |
| `READ_MEM` | 0x07 | Read from effective address |
| `EXECUTE` | 0x08 | ALU operation |
| `WRITE_MEM` | 0x09 | Write to memory |
| `PUSH` | 0x0A | Push to stack |
| `PULL` | 0x0B | Pull from stack |
| `BRANCH` | 0x0C | Branch decision |
| `BRANCH_TAKE` | 0x0D | Branch taken, add offset |
| `JSR_PUSH_HI` | 0x0E | JSR: push PC high |
| `JSR_PUSH_LO` | 0x0F | JSR: push PC low |
| `RTS_PULL_LO` | 0x10 | RTS: pull PC low |
| `RTS_PULL_HI` | 0x11 | RTS: pull PC high |
| `RTI_PULL_P` | 0x12 | RTI: pull status |
| `RTI_PULL_LO` | 0x13 | RTI: pull PC low |
| `RTI_PULL_HI` | 0x14 | RTI: pull PC high |
| `BRK_PUSH_HI` | 0x15 | BRK: push PC high |
| `BRK_PUSH_LO` | 0x16 | BRK: push PC low |
| `BRK_PUSH_P` | 0x17 | BRK: push status |
| `BRK_VEC_LO` | 0x18 | BRK: read vector low |
| `BRK_VEC_HI` | 0x19 | BRK: read vector high |
| `HALT` | 0xFF | Halted |

### Instruction Decoder (`hdl/instruction_decoder.rb`)

Decodes opcodes into control signals. Supports all 56 official opcodes plus their addressing mode variants (151 valid opcodes).

**Instruction Categories:**
| Type | Instructions | Count |
|------|--------------|-------|
| ALU | ADC, SBC, AND, ORA, EOR, CMP | 6 |
| Load | LDA, LDX, LDY | 3 |
| Store | STA, STX, STY | 3 |
| Transfer | TAX, TXA, TAY, TYA, TSX, TXS | 6 |
| Increment | INC, INX, INY | 3 |
| Decrement | DEC, DEX, DEY | 3 |
| Shift | ASL, LSR, ROL, ROR | 4 |
| Branch | BCC, BCS, BEQ, BMI, BNE, BPL, BVC, BVS | 8 |
| Jump | JMP (abs), JMP (ind), JSR | 3 |
| Return | RTS, RTI | 2 |
| Stack | PHA, PHP, PLA, PLP | 4 |
| Flags | CLC, SEC, CLI, SEI, CLV, CLD, SED | 7 |
| Other | BIT, NOP, BRK | 3 |

### Address Generator (`hdl/address_gen.rb`)

Calculates effective addresses for all 13 addressing modes.

**Addressing Modes:**
| Mode | Code | Example | Description | Cycles |
|------|------|---------|-------------|--------|
| Implied | 0x00 | `CLC` | No operand | 2 |
| Accumulator | 0x01 | `ASL A` | Operates on A | 2 |
| Immediate | 0x02 | `LDA #$42` | 8-bit literal | 2 |
| Zero Page | 0x03 | `LDA $00` | 8-bit address (page 0) | 3 |
| Zero Page,X | 0x04 | `LDA $00,X` | ZP + X register | 4 |
| Zero Page,Y | 0x05 | `LDX $00,Y` | ZP + Y register | 4 |
| Absolute | 0x06 | `LDA $1234` | 16-bit address | 4 |
| Absolute,X | 0x07 | `LDA $1234,X` | Absolute + X | 4+ |
| Absolute,Y | 0x08 | `LDA $1234,Y` | Absolute + Y | 4+ |
| Indirect | 0x09 | `JMP ($1234)` | Pointer dereference | 5 |
| Indexed Indirect | 0x0A | `LDA ($00,X)` | (ZP + X) pointer | 6 |
| Indirect Indexed | 0x0B | `LDA ($00),Y` | (ZP) + Y | 5+ |
| Relative | 0x0C | `BNE label` | PC + signed offset | 2+ |
| Stack | 0x0D | `PHA` | Stack operations | 3-4 |

**Page Boundary Crossing:** Modes marked with "+" take an extra cycle when crossing page boundaries.

### Datapath (`hdl/datapath.rb`)

Integrates all CPU components with internal buses and control signals.

**Subcomponents:**
- **Registers** (`hdl/registers/`)
  - A, X, Y (8-bit general purpose)
  - Program Counter (16-bit)
  - Stack Pointer (8-bit, fixed to page $01)
  - Instruction Register (8-bit)
  - Address Latch (16-bit)
  - Data Latch (8-bit)
- **Status Register** - N, V, B, D, I, Z, C flags
- **ALU** - 14 operations
- **Control Unit** - 26-state FSM
- **Instruction Decoder** - Opcode to control signals
- **Address Generator** - Effective address calculation

### Memory (`hdl/memory.rb`)

64KB addressable memory with RAM and ROM regions.

**Memory Map:**
| Range | Size | Description |
|-------|------|-------------|
| $0000-$00FF | 256B | Zero Page |
| $0100-$01FF | 256B | Stack |
| $0200-$07FF | 1.5KB | Free RAM |
| $0000-$7FFF | 32KB | RAM (total) |
| $8000-$FFFF | 32KB | ROM (program space) |
| $FFFA-$FFFB | 2B | NMI Vector |
| $FFFC-$FFFD | 2B | Reset Vector |
| $FFFE-$FFFF | 2B | IRQ/BRK Vector |

## Simulation Backends

RHDL provides multiple simulation backends for the 6502 with different performance characteristics.

### ISA Simulator (`utilities/simulators/isa_simulator.rb`)

Fast instruction-level simulator for performance-critical applications. Executes instructions directly without HDL simulation overhead.

```ruby
require 'rhdl'
require_relative 'examples/mos6502/utilities/simulators/isa_simulator'

sim = RHDL::Examples::MOS6502::ISASimulator.new
sim.memory[0xFFFC] = 0x00  # Reset vector low
sim.memory[0xFFFD] = 0x80  # Reset vector high ($8000)

# Load program at $8000
program = [0xA9, 0x42, 0x00]  # LDA #$42; BRK
program.each_with_index { |b, i| sim.memory[0x8000 + i] = b }

sim.reset
sim.run(1)  # Execute LDA

puts "A = $#{sim.a.to_s(16).upcase}"  # A = $42
```

**Features:**
- All 56 official instructions
- All 13 addressing modes
- Full BCD arithmetic support
- Cycle-accurate timing
- Memory callback support for I/O

### Native Rust Extension (`utilities/simulators/isa_simulator_native.rb`)

High-performance ISA simulator implemented in Rust for ~7x speedup.

```ruby
require 'rhdl'
require_relative 'examples/mos6502/utilities/simulators/isa_simulator_native'

# Run bundle exec rake native:build native:check first.
sim = RHDL::Examples::MOS6502::ISASimulatorNative.new
begin
  sim.load_bytes([0xa9, 0x42], 0x8000)
  sim.poke(0xfffc, 0)
  sim.poke(0xfffd, 0x80)
  sim.reset
  sim.step
  p sim.a  # => 66
ensure
  sim.close
end
```

**Performance Comparison:**
| Backend | Instructions/sec | Relative Speed |
|---------|-----------------|----------------|
| HDL Simulation | ~50,000 | 1x |
| Ruby ISA | ~500,000 | 10x |
| Native Rust | ~3,500,000 | 70x |

### Ruby ISA Runner

Run the built-in demo with the Ruby instruction-set simulator.

```ruby
require 'rhdl'
require_relative 'examples/mos6502/utilities/runners/headless_runner'

runner = RHDL::Examples::MOS6502::HeadlessRunner.with_demo(mode: :isa, sim: :ruby)
runner.reset
runner.run_steps(16)
p runner.cpu_state
```

### IR Simulator

To run the HDL CPU, install the [CIRCT tools](circt.md#install-the-compiler)
and build the native extensions. The `ir` mode uses the word-level runtime.
The `netlist` mode simulates gates. Both accept `interpret`, `jit` and
`compile` as the native backend.

```bash
bundle exec rhdl examples mos6502 --mode ir --sim jit --demo
bundle exec rhdl examples mos6502 --mode netlist --sim compile --demo
```

## Assembler

The two-pass assembler (`spec/support/mos6502_assembler.rb`) supports the full 6502 instruction set.

**Features:**
- All official mnemonics and addressing modes
- Labels (forward and backward references)
- Equates and constants
- Directives: `.ORG`, `*=`, `.BYTE`, `.WORD`, `.END`
- Expressions with `+`, `-`, `<` (low byte), `>` (high byte)
- Comments with `;`
- Case-insensitive mnemonics

**Example Program:**
```asm
        *= $8000        ; Set origin
COUNT   = $10           ; Equate

START:  LDA #0          ; Initialize
        STA COUNT
LOOP:   INC COUNT       ; Increment
        LDA COUNT
        CMP #10
        BNE LOOP        ; Loop until 10
        BRK

        .BYTE $FF, $00  ; Data bytes
        .WORD START     ; 16-bit address (little-endian)
        .WORD >START    ; High byte only
        .WORD <START    ; Low byte only
```

**API Usage:**
```ruby
require 'rhdl'
require_relative 'spec/support/mos6502_assembler'

source_code = "LDA #42\nSTA $00\nBRK"
assembler = RHDL::Examples::MOS6502::Assembler.new
program = assembler.assemble(source_code, 0x8000)
File.binwrite("program.bin", program.pack("C*"))
```

## Test Programs

The `spec/examples/mos6502/` directory contains comprehensive tests including:

### Algorithms (`algorithms_spec.rb`)

- **Bubble Sort**: Sorts 8-byte array in zero page
- **Fibonacci**: Computes Fibonacci sequence
- **Multiplication**: 8x8 → 16-bit multiply
- **Division**: 16÷8 → quotient and remainder
- **String Operations**: Length, copy, compare

### Instructions (`instructions_spec.rb`)

129 tests covering all official instructions:
- Load/Store operations
- Arithmetic (ADC, SBC with BCD)
- Logic (AND, ORA, EOR)
- Shifts/Rotates
- Branches (all 8 conditions)
- Stack operations
- Transfers
- Flag operations

### Addressing Modes (`addressing_modes_spec.rb`)

Tests for all 13 addressing modes including edge cases:
- Page boundary crossing
- Zero page wrapping
- Indirect addressing (including JMP bug at $xxFF)

## File Structure

```
examples/mos6502/
├── hdl/                        # HDL components
│   ├── cpu.rb                  # Main CPU class
│   ├── alu.rb                  # Arithmetic Logic Unit
│   ├── control_unit.rb         # 26-state FSM
│   ├── instruction_decoder.rb  # Opcode decoder
│   ├── address_gen.rb          # Address calculation loader
│   ├── address_gen/            # Address generator components
│   │   ├── address_generator.rb
│   │   └── indirect_address_calc.rb
│   ├── memory.rb               # 64KB memory
│   ├── harness.rb              # Test harness wrapper
│   └── registers/              # Register components
│       ├── registers.rb        # A, X, Y registers
│       ├── program_counter.rb  # 16-bit PC
│       ├── stack_pointer.rb    # 8-bit SP
│       ├── status_register.rb  # Status flags (P register)
│       ├── instruction_register.rb
│       ├── address_latch.rb
│       └── data_latch.rb
│
└── utilities/
    ├── simulators/             # Ruby and native ISA implementations
    ├── runners/                # Headless, ISA, Ruby, IR, netlist and Verilator
    ├── apple2/                 # Apple II bus and harness
    ├── input/                  # Disk II controller
    ├── output/                 # Audio
    └── renderers/              # Terminal display
```

## Testing

The implementation is thoroughly tested with 189+ tests covering:

- All official instructions (129 tests in `instructions_spec.rb`)
- All addressing modes
- BCD arithmetic
- Stack operations
- Interrupts and BRK
- Algorithmic tests: bubble sort, Fibonacci, multiplication (`algorithms_spec.rb`)

**Running Tests:**
```bash
# Run all 6502 tests
bundle exec rake spec[mos6502]

# Run in parallel (faster)
bundle exec rake pspec[mos6502]

# Run specific test file
bundle exec rspec spec/examples/mos6502/integration/instructions_spec.rb

# Run with documentation format
bundle exec rspec spec/examples/mos6502/ --format documentation
```

## Performance Benchmarks

Run benchmarks comparing different backends:

```bash
# Benchmark CPU simulation backends
bundle exec rake bench:native[mos6502]
```

**Typical Results (1 million instructions):**

| Backend | Time | IPS |
|---------|------|-----|
| Ruby ISA | ~2.0s | 500K |
| Native Rust | ~0.3s | 3.5M |
| Speedup | | 7x |

## Debugging

### Disassembly

The Ruby harness can disassemble memory without stepping the CPU.
Load the same three instructions as in the [CPU example](#cpu-hdlcpurb).

```ruby
require 'rhdl'
require_relative 'examples/mos6502/hdl/harness'

cpu = RHDL::Examples::MOS6502::Harness.new
cpu.load_program([0xa9, 0x42, 0x85, 0x00, 0x00], 0x8000)
puts cpu.disassemble(0x8000, 3)
```

### Breakpoints

Continue with that harness. `run` checks the program counter after
each instruction. Stop before BRK and inspect the accumulator, flags,
program counter and cycle count with `status_string`. Uppercase flags
are set.

```ruby
cpu.add_breakpoint(0x8004)
begin
  cpu.run(3)
  raise 'Missed the breakpoint' unless cpu.pc == 0x8004
  puts cpu.status_string
  p cpu.read_mem(0)  # => 66
ensure
  cpu.remove_breakpoint(0x8004)
end
```

## References

- [6502 Instruction Set](http://www.6502.org/tutorials/6502opcodes.html)
- [6502 Addressing Modes](http://www.emulator101.com/6502-addressing-modes.html)
- [Visual 6502](http://www.visual6502.org/)
- [Nesdev Wiki](https://www.nesdev.org/wiki/CPU)
- [6502 Decimal Mode](http://www.6502.org/tutorials/decimal_mode.html)

## See Also

- [Apple II Emulation](apple2.md) - Apple II system using 6502
- [Simulation Backends](simulation.md) - All simulation options
- [DSL Reference](dsl.md) - RHDL DSL documentation
