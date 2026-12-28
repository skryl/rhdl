// Run a real WebAssembly interpreter using the same binary plan as native.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const [file, reference] = process.argv.slice(2);
const module = new WebAssembly.Module(readFileSync(file));
assert.deepEqual(WebAssembly.Module.imports(module), []);
if (reference) {
  const api = mod => WebAssembly.Module.exports(mod).sort((a, b) => a.name.localeCompare(b.name));
  assert.deepEqual(api(module), api(new WebAssembly.Module(readFileSync(reference))));
}

const sim = new WebAssembly.Instance(module).exports;
const plan = readFileSync(new URL('register.rhdp', import.meta.url));
const bytes = plan.length + 20;
const ptr = sim.sim_wasm_alloc(bytes);
const out = (ptr + plan.length + 3) & ~3;
const clock = out + 4;
const d = clock + 6;
const q = d + 2;
new Uint8Array(sim.memory.buffer, ptr, plan.length).set(plan);
new Uint8Array(sim.memory.buffer, clock, 10).set(Buffer.from('clock\0d\0q\0'));
const ctx = sim.sim_create(ptr, plan.length, 14, 0);
try {
  assert.notEqual(ctx, 0);
  assert.equal(sim.ir_sim_get_memory_idx(ctx, q), -1);
  assert.equal(typeof sim.ir_sim_mem_write_bytes, 'function');
  const poke = (name, value) => assert.equal(sim.sim_signal(ctx, 3, name, 0, value, 0), 1);
  const tick = () => assert.equal(sim.sim_exec(ctx, 1, 0, 0, 0, 0), 1);
  const peek = () => {
    assert.equal(sim.sim_signal(ctx, 2, q, 0, 0, out), 1);
    return new DataView(sim.memory.buffer).getUint32(out, true);
  };
  let previous = 0;
  for (const data of [1, 250, 7, 255, 0]) {
    poke(d, data);
    poke(clock, 0);
    tick();
    assert.equal(peek(), previous);
    poke(clock, 1);
    tick();
    assert.equal(peek(), data);
    previous = data;
  }
} finally {
  if (ctx) sim.sim_destroy(ctx);
  sim.sim_wasm_dealloc(ptr, bytes);
}
console.log('Verified WebAssembly register edge behavior and browser ABI.');
