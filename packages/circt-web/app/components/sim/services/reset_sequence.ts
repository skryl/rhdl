interface ResetTarget {
  runner_run_cycles?(count: number, key: number, ready: boolean): unknown;
  run_ticks?(count: number): void;
  has_signal(name: string): boolean;
  poke(name: string, level: number): unknown;
  reset(): void;
}

// The Apple II style reset drives the physical input for one clock before
// releasing it. The generic debugger reset calls the simulator reset ABI.
export function resetBoard(sim: ResetTarget, releaseCycles: number) {
  if (!sim.has_signal('reset')) {
    sim.reset();
    return false;
  }
  const run = (cycles: number) => {
    if (sim.runner_run_cycles) sim.runner_run_cycles(cycles, 0, false);
    else sim.run_ticks?.(cycles);
  };
  sim.poke('reset', 1);
  run(1);
  sim.poke('reset', 0);
  if (releaseCycles > 0) run(releaseCycles);
  return true;
}
