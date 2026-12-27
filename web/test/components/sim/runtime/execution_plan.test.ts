import { expect, test } from 'bun:test';
import { sha256 } from '@noble/hashes/sha2.js';
import { bytesToHex, concatBytes } from '@noble/hashes/utils.js';
import { parseIrMeta } from '../../../../app/core/lib/ir_meta_utils';
import { supportsRunnerBackend, getBackendDef } from '../../../../app/components/sim/runtime/backend_defs';
import { createSimRuntimeController } from '../../../../app/components/sim/controllers/runtime_controller';
import {
  describeLocalPlan, readExecutionPlan, validatePlan
} from '../../../../app/components/sim/runtime/execution_plan';

function model() {
  const word = (n: number) => Uint8Array.of(n, n >> 8, n >> 16, n >> 24);
  const name = (s: string) => concatBytes(word(s.length), new TextEncoder().encode(s));
  const id = sha256(name('counter'));
  const payload = concatBytes(name('counter'), word(2), name('clk'), word(1), word(0),
    name('q'), word(8), word(1), word(0), word(1), name('r'), word(8), name('0'),
    word(0), word(0), word(0), word(0), word(0));
  const header = concatBytes(new TextEncoder().encode('RHDP'), word(1), word(payload.length), id);
  const plan = concatBytes(header, sha256(concatBytes(header, payload)), payload);
  const descriptor = {
    abi: 1, path: './assets/fixtures/cpu/ir/counter.rhdp', profile: 'hw-comb-seq-1',
    target: 'wasm32-unknown-unknown', sha256: bytesToHex(sha256(plan)), model_id: bytesToHex(id)
  };
  return { plan, descriptor };
}

test('loads a saved binary plan and exposes the names for the generic runner', async () => {
  const { plan } = model();
  const meta = parseIrMeta(describeLocalPlan(plan));
  expect(meta.names).toEqual(['clk', 'q', 'r']);
  expect(meta.widths.get('r')).toBe(8);
  expect(meta.signalInfo.get('q')?.direction).toBe('out');
  expect(await readExecutionPlan(meta.ir, undefined, fetch)).toEqual(plan);
  expect(await readExecutionPlan({ name: 'legacy' }, undefined, fetch)).toBeUndefined();
});

test('checks the envelope, model binding, target and checksum before worker startup', async () => {
  const { plan, descriptor } = model();
  expect(() => validatePlan(plan, descriptor)).not.toThrow();
  expect(() => validatePlan(plan.slice(0, 35))).toThrow(/header/i);
  expect(() => validatePlan(plan.slice(0, -1))).toThrow(/length/i);
  expect(() => validatePlan(plan, { ...descriptor, model_id: '0'.repeat(64) })).toThrow(/identity/i);
  expect(() => validatePlan(plan, { ...descriptor, target: 'x86_64' })).toThrow(/target/i);
  expect(() => validatePlan(plan, { ...descriptor, sha256: '0'.repeat(64) })).toThrow(/digest/i);
  const corrupt = plan.slice();
  corrupt[100] ^= 1;
  expect(() => validatePlan(corrupt)).toThrow(/checksum/i);
  const binding = { model_id: descriptor.model_id, path: './assets/pkg/demo.wasm', sha256: '1'.repeat(64) };
  const meta = { rhdl_model: descriptor };
  const request = async (url: string) => {
    expect(url).toBe(descriptor.path);
    return new Response(plan.slice().buffer);
  };
  expect(await readExecutionPlan(meta, binding, request)).toEqual(plan);
  await expect(readExecutionPlan({}, binding, request)).rejects.toThrow(/missing/i);
  await expect(readExecutionPlan(meta, { ...binding, model_id: '0'.repeat(64) }, request))
    .rejects.toThrow(/identity/i);
  await expect(readExecutionPlan({ rhdl_model: { ...descriptor, path: '../other' } }, binding, request))
    .rejects.toThrow(/path/i);
});

test('uses generated availability and refuses a swapped simulator before instantiation', async () => {
  const { descriptor } = model();
  const preset = { id: 'apple2', simulators: { compiler: {
    path: './assets/pkg/demo.wasm', sha256: '0'.repeat(64), model_id: descriptor.model_id
  } } };
  expect(supportsRunnerBackend(preset, 'compiler')).toBe(true);
  expect(supportsRunnerBackend(preset, 'jit')).toBe(false);
  expect(supportsRunnerBackend(preset, 'arcilator')).toBe(false);
  let calls = 0;
  const ctrl = createSimRuntimeController({
    state: { backend: 'compiler' }, runtime: {}, getBackendDef,
    currentRunnerPreset: () => preset, fetchImpl: async () => new Response(new ArrayBuffer(4)),
    webAssemblyApi: { instantiate: () => ++calls, instantiateStreaming: () => ++calls }
  });
  await expect(ctrl.ensureBackendInstance()).rejects.toThrow(/digest/i);
  expect(calls).toBe(0);
});
