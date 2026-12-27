import test from 'node:test';
import assert from 'node:assert/strict';
import {
  registerSimulationModule, SimulationWorker
} from '../../../../app/components/sim/runtime/simulation_worker';

test('worker boot uses the selected module, without a second backend lookup', async () => {
  const wasm = await WebAssembly.instantiate(Uint8Array.of(0, 97, 115, 109, 1, 0, 0, 0));
  const source = { instance: registerSimulationModule(wasm), ir: '{}', backend: 'compiler' };
  assert.equal(source.instance, wasm.instance);
  const sent: unknown[] = [];
  const responses: string[] = [];
  const errors: Error[] = [];
  let terminated = 0;
  const endpoint = Object.assign(new EventTarget(), {
    postMessage: (...args: unknown[]) => sent.push(args),
    terminate: () => terminated++
  }) as unknown as Worker;
  const worker = new SimulationWorker<{ bytes: Uint8Array }, number, string>(
    'stub', source, { bytes: Uint8Array.of(5) }, msg => responses.push(msg), e => errors.push(e), () => endpoint
  );
  worker.post(7);
  assert.deepEqual(sent, [[{ module: wasm.module, ir: '{}', backend: 'compiler', init: { bytes: Uint8Array.of(5) } }], [7, []]]);
  endpoint.onmessage!.call(endpoint, { data: 'step' } as MessageEvent);
  const late = endpoint.onmessage!;
  endpoint.dispatchEvent(new Event('messageerror'));
  late.call(endpoint, { data: 'stale' } as MessageEvent);
  worker.destroy();
  assert.equal(terminated, 1);
  assert.equal(errors.length, 1);
  assert.deepEqual(responses, ['step']);
});
