import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { WasmIrSimulator } from '../../../../app/components/sim/runtime/wasm_ir_simulator';
import { createMachine } from '../../../../app/components/sim/workers/machine';

import { counterIr as ir } from '../../../fixtures/counter_ir';

test('a worker-owned manual design stops at the exact clock edge and reports coherent values', async () => {
  const bytes = readFileSync(new URL('../../../../assets/pkg/ir_interpreter.wasm', import.meta.url));
  const sim = new WasmIrSimulator(new WebAssembly.Instance(new WebAssembly.Module(bytes)), ir);
  try {
    const machine = createMachine(sim, {
      preset: { id: 'generic' }, names: ['q','state','clk','unknown'], clocks: ['clk'], baseURL: 'https://example.test/'
    });
    const boot = await machine({ type: 'boot' });
    assert.ok(boot.metadata);
    assert.equal(boot.metadata.names.includes('unknown'), false);
    const index = boot.metadata.names.indexOf('q');
    assert.ok(index >= 0);
    let snapshots = 0;
    const readSignals = sim.peekSignals.bind(sim);
    sim.peekSignals = (names: string[], indices: number[]) => {
      snapshots++;
      return readSignals(names, indices);
    };
    const result = await machine({
      type: 'advance', count: 100, clock: 'clk', breakpoints: [{ name: 'q', value: 3n }]
    });
    assert.equal(result.execution?.cycles_run, 3);
    assert.deepEqual(result.execution?.hit, { signal: 'q', value: 3n });
    assert.equal(result.snapshot?.signals[index], 3);
    const next = await machine({ type: 'advance', count: 9, clock: 'clk' });
    assert.equal(snapshots, 2, 'one indexed signal snapshot per accepted batch');
    assert.equal(next.snapshot?.signals[index], 12);
    assert.equal(result.snapshot?.signals[index], 3);
    assert.equal(sim.peek('q'), 12);
  } finally { sim.destroy(); }
});
