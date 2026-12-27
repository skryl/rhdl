import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createWasmImportObject } from '../../../../app/components/sim/controllers/runtime_controller';
import { WasmIrSimulator } from '../../../../app/components/sim/runtime/wasm_ir_simulator';
import { counterIr } from '../../../fixtures/counter_ir';

function moduleInstance(name: string) {
  const bytes = readFileSync(new URL('../../../../assets/pkg/' + name + '.wasm', import.meta.url));
  return new WebAssembly.Instance(new WebAssembly.Module(bytes), createWasmImportObject());
}

test('Apple II Arcilator reclaims its fixed staging heap after startup and breakpoint lookups', () => {
  const wasm = moduleInstance('apple2_arcilator');
  const { sim_wasm_alloc: alloc, sim_wasm_dealloc: free } = wasm.exports as Record<string, CallableFunction>;
  function nextSlot() {
    const slot = alloc(8);
    free(slot, 8);
    return slot;
  }
  const before = nextSlot();
  const sim = new WasmIrSimulator(wasm, '{}', 'arcilator');
  try {
    const booted = nextSlot();
    for (let i = 0; i < 4096; i++) assert.ok(sim.get_signal_idx('pc_debug') >= 0);
    assert.equal(nextSlot(), booted, 'temporary storage leaked on each lookup');
    assert.equal(booted, before, 'temporary storage leaked at boot');
  } finally { sim.destroy(); }
});

test('an indexed snapshot uses one temporary allocation and survives WASM memory growth', () => {
  const sim = new WasmIrSimulator(moduleInstance('ir_interpreter'), counterIr);
  try {
    sim.run_clock_ticks('clk', 23);
    const names = ['q', 'state', 'clk', 'q'];
    const indices = names.map(name => sim.get_signal_idx(name));
    const expected = names.map(name => sim.peek(name));
    const read = sim.e.sim_signal;
    const alloc = sim.alloc.bind(sim);
    let allocations = 0;
    sim.alloc = (n: number) => { allocations++; return alloc(n); };
    let calls = 0;
    sim.e.sim_signal = (...args: number[]) => {
      if (++calls === 2) sim.e.memory.grow(1);
      return read(...args);
    };
    const snapshot = sim.peekSignals(names, indices);
    assert.equal(allocations, 1);
    assert.equal(calls, names.length);
    assert.deepEqual(Array.from(snapshot), expected);
    sim.run_clock_ticks('clk', 1);
    assert.equal(sim.peek('q'), 24);
    assert.equal(snapshot[0], 23);
    assert.deepEqual(Array.from(sim.peekSignals(['q', 'missing', 'clk'], [-1, -1, indices[2]])),
      [24, 0, sim.peek('clk')]);
  } finally { sim.destroy(); }
});

test('a failed signal read releases scratch storage without publishing a partial result', () => {
  const sim = new WasmIrSimulator(moduleInstance('ir_interpreter'), counterIr);
  try {
    const index = sim.get_signal_idx('q');
    const release = sim.dealloc.bind(sim);
    let frees = 0;
    sim.dealloc = (ptr: number, size: number) => { frees++; release(ptr, size); };
    sim.e.sim_signal = () => { throw new Error('injected failure'); };
    assert.throws(() => sim.peekSignals(['q'], [index]), /injected failure/);
    assert.equal(frees, 1);
    sim.e.sim_wasm_alloc = () => 0;
    assert.throws(() => sim.peekSignals(['q'], [index]), /allocat/i);
  } finally { sim.destroy(); }
});
