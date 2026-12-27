# Game Boy gameplay regression for raised and handwritten RTL

## Status

Completed 2026-12-27

## Context

Existing imported Game Boy parity tests compare short DMG boot traces. At
four million system clocks the LCD has completed three frames, all blank.
That does not establish that the CPU exits boot, switches cartridge banks,
draws the game, or reads the joypad.

## Goals and non-goals

Boot the bundled DMG firmware and Prince of Persia cartridge on the raised
MiSTer design. Exercise the ordinary joypad input and identify title, start,
first level, crouching, running, pausing and falling into the next room
by their LCD output. Check staged MiSTer against the same sequence. Bring
the handwritten Game Boy RTL to the same milestones through its normal
boot path. Keep the original ROMs and all guest state under hardware
control. Game completion and real-time speed are outside scope.

## Phased plan and exit criteria

1. Establish a baseline. Compare the explicit raised export and staged
   traces through boot. Reproduce any runtime or lowering discrepancy with
   a focused failing test before fixing it. Exit when both paths reliably
   exercise the same board interface and the native compiler passes a
   targeted check.
2. Establish gameplay. Record the first divergence or missing milestone
   with its cycle count, CPU state, frame count and framebuffer digest.
   Follow the guest bus and source RTL to fix any discrepancy. Exit when
   the unmodified ROM reaches the title and responds to Start, direction
   and action inputs on the imported design.
3. Automate the sequence. Demonstrate that an incorrect checkpoint fails
   with useful diagnostics, then check the fixed expectations from a fresh
   import and run adjacent regressions. Exit when the slow test is
   reproducible with a documented invocation.
4. Bring up the handwritten board. Capture its cold firmware and first
   mismatching LCD output, reproduce missing bus or timing behavior in
   focused tests, then verify CPU, LCD, DMA and P1 through guest reads
   and writes. Exit when the firmware scrolls the logo and enters the
   cartridge with working LCD output.
5. Replay on the handwritten board. Compare complete frames and real
   controls at every milestone, allowing for the board clock divider and
   documented differences in LCD startup timing. Exit when the scripted
   user actions and screen checks pass from a clean boot in Verilator and
   on the default native IR compiler.

## Acceptance criteria

- Exercise the raised RHDL through a genuine export and the staged
  reference with identical input timing.
- Use the same original firmware, game and sequence of actions on the
  handwritten RTL with no injected CPU, RAM or framebuffer state.
- Verify completed 160 by 144 frames, actual pixels and game progression.
- Fail the selected gameplay test on missing prerequisites, a missed
  milestone or an unexpected picture.
- Keep the multi-minute or longer simulation outside the default suite.

## Risks and mitigations

- A blank boot screen or autonomous animation can satisfy weak progress
  checks. Pin distinct frames and verify responses to the scripted inputs.
- The imported design uses eight system clocks per DMG dot. Count system
  clocks explicitly and use native batching.
- A source selection fallback can compare the same artifact twice. Select
  the staged and raised paths explicitly and check their origin. Copy
  only the raised Ruby files into a clean directory and compare the
  exact MLIR sent to the Verilog exporter with a separate fresh
  elaboration of the resulting Gameboy top.

## Implementation checklist

- [x] Compare raised, staged and native boot behavior.
- [x] Exercise the cartridge, LCD and guest input through the first level.
- [x] Run the repeatable gameplay regression and adjacent tests.
- [x] Verify the handwritten bus and video path through the title screen.
- [x] Verify scripted gameplay on the handwritten board in Verilator.
- [x] Repeat the same script with the default native IR compiler.

## Verification notes

The original wrapper made every Verilator net externally writable and
settled each edge twice. The probe and input-change specs first failed on
those behaviors. The optimized wrapper retains read access to the probes
in use, clocks both edges, and settles again when an external input
changes. The staged reference and raised export match the unoptimized
reference at four million clocks. A separate fresh import with the same
firmware and cartridge matched across the native IR compiler, staged
Verilog and raised export at five points through 32,768 clocks, including
20 shared CPU and LCD observations and the framebuffer digest.

The raised gameplay test ran from 76 Ruby source files in an otherwise
empty source directory. The MLIR passed to `verilog_from_mlir` had the
same SHA-256 as a fresh elaboration of that Ruby hierarchy
(`0eeba4cc908f437a2f6ed631d2dbd21d5e5e70bea5b35bb06b0ff7a3967f4597`
on this run). The test computes the reference digest on each run so
legitimate code generation changes do not require a new fixture.
The staged and raised RSpec runs agreed on clocks, frame count, scanline,
PC and SHA-256 at all 17 checkpoints. Both reached the lower chamber on
frame 1,422 after 808,658,176 system clocks, at LY 147 and PC `$3330`.

Both strict gameplay runs compiled their selected Verilator sources.
A separate cache check changed one staged Verilog file, one included
SystemVerilog file and the normalized Verilog in turn, keeping file sizes
and timestamps unchanged. Five of six Verilator and Arcilator cache keys
initially missed the edit. All six now change, and both runners reject
a missing source selected on the CLI. A live Arcilator JIT run through LLVM
`lli` returned all 64 state fields, including the two previously omitted
VRAM probes. After 1,000 clocks the JIT reported PC `$000b`, matching the
saved-core AOT run and the native interpreter, JIT and compiler.

During Start at clock 260,932,864, the raised wrapper held the previous
cartridge byte `0x0c` on the inactive bus. The staged wrapper drove
`0xff`. The imported wrappers now share the same read timing. The
gameplay check samples that bus between reads and compares the public
program counter to the SM83 register at each screen.

The gameplay reference uses a separate PyBoy run with the same firmware,
cartridge and MiSTer boot register behavior. Hold times use system
clocks since reset release. The LCD buffer updates during a scan, so
checkpoints sample VBlank and verify the scanline along with every pixel.
Independent replays omitting one of the ten holds at a time changed the
following screen. Restoring the input sequence reproduced the reference
frames. The staged reference and raised export also matched each other
on the room transition at clock 748,546,432. At pixel (144, 90) MiSTer
draws palette index 1 and PyBoy draws 3. Preserve this hardware frame
as a separate check and compare the next complete frame against PyBoy.
As a negative check of the test itself, asking for the scrolling
logo at four million clocks failed on the blank third frame and reported
the board clock, PC and both digests.

The handwritten board originally started the LCD before the firmware
enabled it. Its P1 selector ignored CPU writes, and the interrupt flag
register did not accept the written bits. Fixing those exposed the
SM83 failing to write the result of `RES 0,(HL)` to IF. The boot loop
kept seeing the first VBlank request and exited in fewer than half a
million dots. Focused CPU programs now exercise the selector, interrupts,
VBK and the missing CB memory write cycle. A separate small reset
program dispatches synthetic unit cartridges through FF50. The full
firmware test and the gameplay regression use the bundled bytes.

The handwritten board now reaches the same title framebuffer after
the scrolling and complete logo checks. Guest code transfers all 160
bytes from WRAM, VRAM and cartridge ROM to OAM and compares the copied
bytes. FF50 exposes the boot options only while firmware is mapped. The
initial playthrough stalled at the story even though the game read
Start. The conditional jump at `$0305` consumed the correct number of
clocks but fell through. All four conditional JP variants and JP (HL)
failed the new PC and timing checks before the decoder fix. The
corrected CPU takes each conditional jump in 16 clocks or falls through
in 12 and can jump to HL in four. A separate transfer check exposed
an extra machine cycle on register loads and stores through HL. Removing
it brought the LCD restart 2,640 dots earlier. The same dot counts now
apply to every button and screen, with a factor of eight for MiSTer.

The CPU audit also found missing conditional CALL and RET behavior,
incomplete RST decoding, and incorrect ADD HL and CCF flags. The first
11,952 one-instruction comparisons with PyBoy passed after those fixes.
Doubling the number of starting states exposed DAA setting carry on
subtraction underflow. DAA now preserves carry after subtraction, with
a regression for all 4,096 combinations of accumulator and Z/N/H/C
flags. The expanded audit passed all 23,904 vectors (498 base and CB
opcodes across 48 states each). It compared registers, flags, PC, SP,
memory write addresses and data, and clock counts. That check excludes
interrupts, HALT, STOP, undefined opcodes and external bus timing. Board
tests cover interrupt delivery during guest execution separately.

Fixing all eight RST vectors exposed an extra write at the first LCD
interrupt. The inactive data bus supplied `$ff`, which the CPU decoded
as RST $38 during interrupt entry. SP reached `$cdfb` instead of
`$cdfd` at dot 19,391,264 and the title restarted repeatedly. The
CPU now inhibits opcode fetch during the interrupt. Direct bus tests
verify exactly two stack writes with the idle bus driven high. A
guest program also waits for VBlank in HALT, returns from the handler,
and copies its result after the first 144 visible lines.

Both handwritten gameplay examples passed from cold power-on through
all 17 full-screen checks, including the one-pixel hardware-specific
room transition. After ten button holds the lower chamber appeared
at dot 101,082,272. Before the subsequent read and LCD timing changes,
both Verilator and the default native compiler recorded frame count
1,424, LY 148 and PC `$3333` at the last checkpoint.
The native replay after the DAA correction took 61 minutes 49 seconds.
All controls went through the ordinary P1 input. The board, CPU,
timer and link checks also passed, including the separate full-firmware
boot through the native IR compiler.

An exploratory frame-by-frame comparison exposed two delayed background
updates in the new-game menu. The guest reads LY while copying tiles,
and its LCD interrupt preempted a different part of the polling loop.
At dot 39,826,444 the CPU entered the same vector with the same registers
as the emulator, but returned to `$0528` instead of `$0532`. The next
tile write to `$9950` consequently arrived after scanout. Direct
measurements of MiSTer video timing showed FF44 transitions three dots
before the next mode 2. Matching that behavior fixed both updates.

Comparing the guest bus from cold boot exposed an earlier STAT timing
error. At PC `$1051` the handwritten CPU read `$c2` instead of `$c3`,
then `$c3` instead of `$c0`. That second read added a polling iteration.
Two short programs reproduce the different modes by starting reads at
dots 565 and 737. The first LCD line after enabling the display lasts
453 dots and skips OAM search. The CPU samples data at T3, so a change
between T2 and T3 is visible to the guest.

The CPU also missed an interrupt arriving as the next opcode fetch
started. A small guest enables LYC coincidence on line 1 and polls LY.
The request at dot 559 becomes visible at 560. The corrected CPU
discards the fetch, reaches the LCD vector at 580, and returns to
`$001a` after reading LY and writing the palette. Direct CPU tests
also cover DI at this boundary, EI immediately followed by DI, HALT
wakeup with both IME values and the repeated fetch when IF becomes
pending exactly at HALT retirement. Seven of the 13 focused CPU and
board examples failed before these fixes. All 13 passed afterwards,
as did all 23,904 opcode comparisons. The checks cover interrupt latency,
stack contents and the number of writes. The handwritten core and the
MiSTer T80 issue those writes on different internal machine cycles.

Separate video probes against MiSTer established the delay from a palette
write to its first visible pixel. A write to FF47 at dot 156 followed by
another at dot 170 affected horizontal positions 66 through 79. Delaying
the palette lookup and registering the output matched the reference.
The OAM and HBlank STAT sources also needed independent timing from the
mode bits. A new cold Verilator replay with all of the CPU and video
changes passed all 17 original screen checks without adjusting any
button times. A separate cold replay of the same board through the
native IR compiler matched Verilator at all 17 checkpoints after the
T3 read fix. Each comparison included the dot, frame number, LY, PC
and SHA-256 of all 23,040 LCD pixels. Both reached the lower chamber
at dot 101,082,272 on frame 1,424, with LY 148 and PC `$3334`.
The updated native board also passed its 19-million-dot test of the
full boot ROM, FF50 unmapping and cartridge execution.

The [browser regression](2026_12_27_gameboy_web_runner_prd.md) uses
the same handwritten hardware and button schedule through the New Game
door. It then leaves the buttons released until the Prince lands. The
compiler WASM matched the corresponding complete LCD frames at the
title, menu and first fall. Separate one-frame Start, Right and Down
tests after restore matched the game's FF8B input byte and the complete
Verilator LCD output after 2, 7 and 6 frames respectively.

### Additional VBlank comparisons

An exploratory replay sampled the title and every VBlank from just
before the first Start press through ten frames past the last checkpoint
(reference frame 400 and frames 450 through 1,450). The staged and
raised designs produced identical pixels on all 1,002 samples. The
handwritten board matched them on 999. MiSTer matched PyBoy on 992
samples, and the handwritten board matched PyBoy on 994.

Of 23,086,080 pixels compared between the handwritten and staged designs,
479 differed. All were on three transitional frames during background
palette changes. T3 bus samples placed the FF47 writes at these DMG dots
and scanlines.

| Frame | FF47 | MiSTer dot | LY | Handwritten dot | LY | Differing pixels |
| --- | --- | --- | --- | --- | --- | --- |
| 486 | `$ff` | 34,021,344 | 0 | 34,021,850 | 1 | 145 |
| 508 | `$1e` | 35,582,556 | 36 | 35,583,446 | 38 | 312 |
| 556 | `$1e` | 38,962,328 | 56 | 38,962,738 | 56 | 22 |

The palette changes took effect one to two visible rows later on
the handwritten board. Each differing pixel showed its color from
either the preceding or the following frame. All three models agreed on both
neighboring frames in each case. The 17 named checkpoints remain exact
whole-frame checks.

The first cartridge fetch at `$0100` sampled on T3 occurred at dot
18,521,510 on the handwritten board and 18,521,532 on MiSTer. The
first Start press at 32,195,264 reached the button reads at 32,261,478
and 32,261,500 respectively. Both CPUs read `$d7` from P1.

The first interrupt timing difference after aligning those fetches
occurred during `SWAP A` at `$1172`. Both CPUs saved `$1174`, but
MiSTer reached the LCD vector four dots earlier relative to its first
cartridge fetch. An isolated LYC test reproduced the difference with
`SWAP A` and `RLC A`. When the interrupt arrived between the CB prefix
and the second byte, the T80 treated the latter as another M1 and took
four machine cycles to dispatch. The handwritten SM83 completes the
two-byte instruction and uses five cycles for the interrupt. Starting
with A = `$91`, both saved the same return address and preserved `$19`
or `$23` respectively across RETI. Moving the instruction one machine
cycle earlier or later removed the difference.

The second Start press at 34,021,092 fell between the final button
reads at PC `$1185`. The handwritten CPU read `$df` two dots before
the press. MiSTer read `$d7` 16 dots after it. The handwritten CPU
needed one more 524-dot poll. The palette writes differed by 528, 912
and 432 dots respectively after aligning the first cartridge fetches.
Between the first and second writes the guest polled STAT and issued
4,620 VRAM writes on each model. Combining four consecutive retries of
identical writes per trace left 4,616 matching address and data pairs.

In a separate diagnostic run, moving the first three Start holds 22 dots
earlier on the handwritten board reduced the three differences to
4, 184 and 0 pixels respectively.
The input phase therefore explains part of the discrepancy. No timing
offset is applied in the regression. These results establish the tested
route through the lower chamber, without claiming equivalence on every
scanline or the rest of the game.

### Cold boot and completed frames

Four comparisons of the handwritten board used incorrect timing
assumptions. After 500,000 dots both CPUs were still at `$00d3` in
the DMG firmware. They reached `$0100` before the boot ROM unmapped.
The two-engine boot test compares registers every 1,000 dots, checks
the `$ff50` address at dot 18,521,505, verifies unmapping on the next
dot and checks the cartridge fetch on dot 18,521,510.

With no buttons pressed, the LCD stays off for the first part of boot.
The game then disables it again while filling VRAM. A Verilator probe
sampled at most 1,024 dots apart first observed LCD power at dot 268,016,
then observed it off at 18,522,548 and back on at 19,344,368. The
display counter stayed at 260 through the second interval. Independent
PyBoy samples showed the same transitions at dots 267,608, 18,521,796
and 19,344,272.

The original comparisons matched at every fixed-cycle sample but failed
on the final frame count. After 100 nominal periods of 70,224 dots the
display had completed 96 frames. After 1,000 periods it had completed
984. The revised comparisons keep every original CPU and pixel check
and compare the requested final frame as well. The compiler, JIT,
interpreter and Verilator reached frame 100 after 104 periods. The
compiler and Verilator reached frame 1,000 after 1,016 periods. A
separate post-boot trace verified VRAM and the display every 100
completed frames for 1,000 frames of cartridge execution.

## Reproduction

Run all four cold boots with the bundled firmware and cartridge, the
Game Boy reference submodule, GHDL, CIRCT, Verilator and the native IR
compiler available.

```sh
INCLUDE_SLOW_TESTS=1 RHDL_IMPORT_PARITY_PROGRESS=1 bundle exec rspec spec/examples/gameboy/import/gameplay_spec.rb
```

Select one path with `-e raised` or `-e staged` for the two strict
imports, `-e handwritten` for the Verilator build of the manual RTL,
or `-e native` for the same manual board through the default IR compiler.
Both imports take 808,658,176 system clocks to reach the last checkpoint.
Each uses a separate fresh, strict import. The handwritten paths use
one board clock per DMG dot.

To reproduce the focused interrupt and read-timing checks separately,
run the following from the repository root.

```sh
bundle exec rspec spec/examples/gameboy/hdl/cpu/sm83_bus_spec.rb \
  spec/examples/gameboy/hdl/gb_spec.rb \
  --example-matches 'HALT|interrupt|T3 of a memory read|shorter first LCD line'
```

Run the four cold boot and display-count checks on the handwritten
board with all three native engines and Verilator available.

```sh
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/gameboy/gameboy_spec.rb \
  -e 'Backend Comparison' -e 'Prince of Persia Long Run'
```
