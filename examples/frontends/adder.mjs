// Minimal external frontend. The compiler accepts stdout as ordinary HW MLIR.
const bits = Number(process.argv[2] || 8)
if (!Number.isSafeInteger(bits) || bits < 1 || bits > 4096) throw new Error('Invalid input width')
const wide = bits + 1
process.stdout.write(`hw.module @adder(in %a: i${bits}, in %b: i${bits}, out sum: i${wide}) {
  %zero = hw.constant false
  %lhs = comb.concat %zero, %a : i1, i${bits}
  %rhs = comb.concat %zero, %b : i1, i${bits}
  %total = comb.add %lhs, %rhs : i${wide} loc("adder.mjs":9:3)
  hw.output %total : i${wide}
}
`)
