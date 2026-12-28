hw.module @Reg8(in %clock : !seq.clock, in %d : i8, out q : i8) {
  %r = seq.compreg %d, %clock : i8
  hw.output %r : i8
}
