hw.module @Reg8(in %clock : !seq.clock, in %d : i8, out q : i8) {
  %r = seq.compreg %d, %clock : i8 loc("counter.sv":7:3)
  hw.output %r : i8
}
func.func @main() {
  arc.sim.instantiate @Reg8 as %dut {
    %low = seq.const_clock low
    %high = seq.const_clock high
    %d = arith.constant 42 : i8
    arc.sim.set_input %dut, "clock" = %low : !seq.clock, !arc.sim.instance<@Reg8>
    arc.sim.set_input %dut, "d" = %d : i8, !arc.sim.instance<@Reg8>
    arc.sim.step %dut : !arc.sim.instance<@Reg8>
    %before = arc.sim.get_port %dut, "q" : i8, !arc.sim.instance<@Reg8>
    arc.sim.emit "q", %before : i8
    arc.sim.set_input %dut, "clock" = %high : !seq.clock, !arc.sim.instance<@Reg8>
    arc.sim.step %dut : !arc.sim.instance<@Reg8>
    %after = arc.sim.get_port %dut, "q" : i8, !arc.sim.instance<@Reg8>
    arc.sim.emit "q", %after : i8
  }
  return
}
