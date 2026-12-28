interface Runner {
  memory: WebAssembly.Memory;
  runner_run?: (...args: number[]) => number | bigint;
}

export function verifyLoad(label: string, written: number | bigint, length: number) {
  if (!length || Number(written) !== length) {
    throw new Error(`${label}: loaded ${written} of ${length} bytes`);
  }
}

// The ABI returns success separately from the unsigned cycles_run field.
// Clear stale warmup data and reacquire the view after possible WASM growth.
export function runChecked(e: Runner, ctx: number, cycles: number, result: number) {
  if (!e.runner_run) throw new Error('Unsupported WASM benchmark: runner_run with cycle counts is required');
  if (!Number.isInteger(cycles) || cycles < 1 || cycles > 0xffffffff) {
    throw new Error('Expected a positive 32-bit cycle count');
  }
  new Uint8Array(e.memory.buffer, result, 20).fill(0);
  const start = performance.now();
  const status = e.runner_run(ctx, cycles, 0, 0, 0, result);
  const runMs = performance.now() - start;
  if (Number(status) !== 1) throw new Error(`runner_run failed with status ${status}`);
  const view = new DataView(e.memory.buffer, result, 20);
  const cyclesRun = view.getUint32(8, true);
  if (cyclesRun !== cycles) throw new Error(`runner_run completed ${cyclesRun} of ${cycles} cycles`);
  return { cyclesRun, runMs, speakerToggles: view.getUint32(12, true) };
}
