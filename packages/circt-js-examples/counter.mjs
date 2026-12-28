// A dependency-free emitter. Consumers can use the design without the ARC harness.
export function counter(bits = 8) {
  if (!Number.isInteger(bits) || bits < 1 || bits > 64) {
    throw new RangeError('Expected a width from 1 to 64 bits');
  }
  const word = 'i' + bits;
  return `hw.module @Counter(in %clock: !seq.clock, in %reset: i1, out count: ${word}) {
  %zero = hw.constant 0 : ${word}
  %one = hw.constant 1 : ${word}
  %q = seq.compreg %next, %clock reset %reset, %zero : ${word} loc("counter.mjs":10:8)
  %next = comb.add %q, %one : ${word} loc("counter.mjs":11:11)
  hw.output %q : ${word}
}
`;
}

// Reset once, then sample the counter on every rising edge.
export function counterBench(bits = 8, cycles = 5) {
  if (!Number.isInteger(cycles) || cycles < 1 || cycles > 1024) {
    throw new RangeError('Expected 1 to 1024 cycles');
  }
  return counter(bits) + `
func.func @main() {
  arc.sim.instantiate @Counter as %dut {
    %high = seq.const_clock high
    %low = seq.const_clock low
    %on = arith.constant true
    %off = arith.constant false
    arc.sim.set_input %dut, "reset" = %on : i1, !arc.sim.instance<@Counter>
    arc.sim.set_input %dut, "clock" = %low : !seq.clock, !arc.sim.instance<@Counter>
    arc.sim.step %dut : !arc.sim.instance<@Counter>
    arc.sim.set_input %dut, "clock" = %high : !seq.clock, !arc.sim.instance<@Counter>
    arc.sim.step %dut : !arc.sim.instance<@Counter>
    arc.sim.set_input %dut, "reset" = %off : i1, !arc.sim.instance<@Counter>
    %start = arith.constant 0 : index
    %end = arith.constant ${cycles} : index
    %one = arith.constant 1 : index
    scf.for %i = %start to %end step %one {
      arc.sim.set_input %dut, "clock" = %low : !seq.clock, !arc.sim.instance<@Counter>
      arc.sim.step %dut : !arc.sim.instance<@Counter>
      arc.sim.set_input %dut, "clock" = %high : !seq.clock, !arc.sim.instance<@Counter>
      arc.sim.step %dut : !arc.sim.instance<@Counter>
      %value = arc.sim.get_port %dut, "count" : i${bits}, !arc.sim.instance<@Counter>
      arc.sim.emit "count", %value : i${bits}
    }
  }
  return
}
`;
}
