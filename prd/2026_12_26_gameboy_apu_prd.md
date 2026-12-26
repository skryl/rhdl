# Handwritten Game Boy audio hardware

**Status** Completed 2026-12-26

## Context

Thirteen pending examples in the Sound spec describe the frame clock,
trigger delays, envelope writes, length transitions, DAC, and CGB
registers. The handwritten board connects audio outputs and a clock
but omits its command bus. The four channels have no register
connections, Sound never advances the frame sequencer, and several
counters cannot represent their reset or reload values.

## Goals and non-goals

Exercise those behaviors through the real handwritten hierarchy on
the existing 8,388,608 Hz enable. Check status, samples and cycle
boundaries with the corresponding MiSTer VHDL where possible.
Preserve the local register-offset interface and the pure Ruby simulator.
This work covers register and signal behavior. It excludes host audio
playback, save-state transport and additional music assets.

## Phases and exit criteria

1. **Clock and channel controls.** Reproduce the disconnected bus and
   inert NR52 flags. Wire the board, frequency registers, triggers, wave
   RAM and sequencer. Require correct enable, length and trigger cycles
   for the four channels, including clock stalls and power transitions.
2. **Channel behavior.** Reproduce the inactive sweep, envelope, sample
   suppression and CGB outputs. Implement the channel counters, step
   events, length enable extra clock, live envelope changes and CGB
   status. Require exact time and value checks.
3. **Digital to analog conversion.** Reproduce the static all-zero mixer.
   Implement signed DAC levels, routing, volume, pop removal and timed
   release to zero. Require positive and negative vectors and timing at
   both sides of the decay boundary.
4. **Integration.** Run the former placeholders alongside the channel
   suite, check the board's register path, and verify fresh compilation.
   Require green APU tests without pending cases.

## Acceptance criteria

All thirteen placeholder behaviors have executable checks, or an
explicitly documented correction when the reference contradicts their
description. The audio inputs are connected on the production board.
The tests work on repeat runs without external audio files.

## Risks and mitigations

Clock enables represent distinct frequencies. Count enabled cycles
explicitly. Use actual reference transactions and integer samples for
timing and signed arithmetic. Distinguish readback masks from stored
bits and keep CPU offset conversion at the board boundary.

## Implementation checklist

- [x] Board bus, frame clock and triggers.
- [x] Channel behavior, length and PCM checks.
- [x] DAC and mixer checks.
- [x] Integration and regressions.

## Verification

All 13 behavior tests failed on the original hardware. A separate SM83
program read `$80` for NR12, NR52 and wave RAM before the audio bus was
connected. Afterward it read `$F2`, `$F1` and `$A5` and produced a left
sample of 672 and a right sample of zero. All 94 regular examples passed.

The VHDL comparison runs the reference directly under GHDL using the
importer's compatibility edits. The Ruby and MLIR models matched 1,604
bus and stereo observations with pop removal off and 1,604 with it on.
The same trace on the native compiler exposed eight one-clock errors
before the live envelope change was delayed to the following enable.
Repeating the trace gave zero differences. The original decay description
used a wall time that disagrees with the counter. The reference reloads
100 and decrements the signed level on zero, giving 101 enabled clocks
per step. The model resets the DAC to silence. The comparison routes
channels after enabling them so it does not depend on an uninitialized
reference DAC.

Run the regular examples and both reference checks from the repository
root with the Game Boy submodule, native simulator, GHDL and CIRCT installed.

```sh
INCLUDE_SLOW_TESTS=1 bundle exec rspec spec/examples/gameboy/hdl/apu
```
