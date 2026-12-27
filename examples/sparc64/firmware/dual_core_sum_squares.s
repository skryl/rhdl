  # Each physical core squares four separate inputs. Both strands reduce
  # the two partial sums. Only strand zero publishes to the host mailbox.
  .section .text
  .global _start
_start:
  # ASR26[13:8] contains {const_cpuid, tid}. Expect thread 0 of cores 0, 1.
  rd %asr26, %g1
  # Reject an inactive strand before a zero status can alias the primary.
  andcc %g1, 1, %g0
  be failure
  nop
  srlx %g1, 8, %g2
  and %g2, 0x3f, %g2
  cmp %g2, 0
  be start_work
  nop
  cmp %g2, 4
  bne failure
  nop

start_work:
  # Offsets 0 and 32 select both the input slice and the publication slot.
  # Each slot contains the raw strand status, partial sum and combined sum.
  sllx %g2, 3, %g2
  sethi %hi(DUAL_CORE_SLOTS), %g6
  or %g6, %lo(DUAL_CORE_SLOTS), %g6
  add %g6, %g2, %g6
  stx %g1, [%g6]
  sethi %hi(inputs), %g1
  or %g1, %lo(inputs), %g1
  add %g1, %g2, %g1
  mov 4, %g3
  clr %g4

square_loop:
  ldx [%g1], %g5
  mulx %g5, %g5, %g5
  add %g4, %g5, %g4
  add %g1, 8, %g1
  subcc %g3, 1, %g3
  bne square_loop
  nop

  stx %g4, [%g6 + 8]
  xor %g6, 32, %g7
wait_for_peer:
  ldx [%g7 + 8], %g5
  cmp %g5, 0
  be wait_for_peer
  nop

  add %g4, %g5, %g5
  stx %g5, [%g6 + 16]
  cmp %g2, 0
  bne finished
  nop

  # Core 0 waits for core 1's independent reduction before completion.
wait_for_reduction:
  ldx [%g7 + 16], %g3
  cmp %g3, 0
  be wait_for_reduction
  nop
  sethi %hi(MAILBOX_VALUE), %g6
  or %g6, %lo(MAILBOX_VALUE), %g6
  stx %g5, [%g6]
  cmp %g3, %g5
  bne failure
  nop
  cmp %g5, 1027
  bne failure
  nop
  mov 1, %g1
  ba publish
  nop
failure:
  mov -1, %g1
publish:
  sethi %hi(MAILBOX_STATUS), %g6
  or %g6, %lo(MAILBOX_STATUS), %g6
  stx %g1, [%g6]
finished:
  ba,a finished
  nop

  .section .data
  .align 32
inputs:
  .xword 2, 3, 5, 7
  .xword 11, 13, 17, 19
