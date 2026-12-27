import test from 'node:test';
import assert from 'node:assert/strict';
import { WorkerChannel } from '../../../../app/components/sim/runtime/worker_channel';
import { registerSimulationModule } from '../../../../app/components/sim/runtime/simulation_worker';

async function createChannel() {
  const wasm = await WebAssembly.instantiate(Uint8Array.of(0,97,115,109,1,0,0,0));
  const source = { instance: registerSimulationModule(wasm), ir: '{}', backend: 'interpreter' };
  const posted: { id: number; command: string }[] = [];
  let terminations = 0;
  const endpoint = Object.assign(new EventTarget(), {
    postMessage(message: { id: number; command: string }) {
      if (message.id) posted.push(message);
    },
    terminate() { terminations++; }
  }) as unknown as Worker;
  const failures: string[] = [];
  const channel = new WorkerChannel<null, string, string>('sim.js', source, null,
    (error: Error) => failures.push(error.message), () => endpoint);
  const answer = (id: number, result: string) =>
    endpoint.onmessage?.call(endpoint, { data: { id, result } } as MessageEvent);
  return { channel, posted, failures, answer, closed: () => terminations };
}

test('only one request is sent at a time, even when input arrives while clocking', async () => {
  const { channel, posted, answer, closed } = await createChannel();
  const step = channel.request('step');
  const input = channel.request('input');
  assert.deepEqual(posted, [{ id: 1, command: 'step' }]);
  answer(1, 'paused');
  assert.equal(await step, 'paused');
  assert.deepEqual(posted[1], { id: 2, command: 'input' });
  answer(2, 'updated');
  assert.equal(await input, 'updated');
  channel.destroy();
  assert.equal(closed(), 1);
});

test('destroy rejects pending and unsent commands and ignores late responses', async () => {
  const { channel, posted, answer, failures, closed } = await createChannel();
  const pending = [channel.request('step'), channel.request('reset')];
  channel.destroy();
  answer(1, 'stale');
  channel.destroy();
  for (const p of pending) await assert.rejects(p, /closed/);
  await assert.rejects(channel.request('step'), /closed/);
  assert.equal(closed(), 1);
  assert.equal(posted.length, 1);
  assert.deepEqual(failures, []);
});

test('invalid reply sequence stops the worker without applying the stale data', async () => {
  const { channel, answer, failures, closed } = await createChannel();
  const step = channel.request('step');
  answer(2, 'bad');
  await assert.rejects(step, /sequence/);
  assert.equal(closed(), 1);
  assert.equal(failures.length, 1);
});
