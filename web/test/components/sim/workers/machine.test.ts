import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { WasmIrSimulator } from '../../../../app/components/sim/runtime/wasm_ir_simulator';
import { createMachine } from '../../../../app/components/sim/workers/machine';

const ir = JSON.stringify({
  circt_json_version: 1, dialects: ['hw', 'comb', 'seq'],
  modules: [{
    name: 'counter',
    ports: [{ name: 'clk', direction: 'in', width: 1 }, { name: 'q', direction: 'out', width: 8 }],
    regs: [{ name: 'state', width: 8, reset_value: 0 }],
    assigns: [{ target: 'q', expr: { kind: 'signal', name: 'state', width: 8 } }],
    processes: [{ name: 'count', clocked: true, clock: 'clk', statements: [{
      kind: 'seq_assign', target: 'state',
      expr: { kind: 'binary', op: '+', width: 8,
        left: { kind: 'signal', name: 'state', width: 8 },
        right: { kind: 'literal', value: 1, width: 8 } }
    }] }],
    nets: [], instances: [], memories: [], write_ports: [], sync_read_ports: [], parameters: {}
  }]
});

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
    const result = await machine({
      type: 'advance', count: 100, clock: 'clk', breakpoints: [{ name: 'q', value: 3n }]
    });
    assert.equal(result.execution?.cycles_run, 3);
    assert.deepEqual(result.execution?.hit, { signal: 'q', value: 3n });
    assert.equal(result.snapshot?.signals[index], 3);
    const next = await machine({ type: 'advance', count: 9, clock: 'clk' });
    assert.equal(next.snapshot?.signals[index], 12);
    assert.equal(result.snapshot?.signals[index], 3);
    assert.equal(sim.peek('q'), 12);
  } finally { sim.destroy(); }
});
