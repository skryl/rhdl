import test from 'node:test';
import assert from 'node:assert/strict';
import { createSchematicRenderWorkerClient } from '../../../../app/components/explorer/services/schematic_render_worker_client';

function createClient(failure?: 'construct' | 'transfer' | 'init' | 'resize') {
  const events: string[] = [];
  let worker!: Worker;
  class ProbeWorker {
    constructor() {
      events.push('construct');
      if (failure === 'construct') throw new Error('blocked');
      worker = this as unknown as Worker;
    }

    postMessage({ type }: { type: string }) {
      events.push(type);
      if (failure === type) throw new Error('cannot post');
    }

    terminate() { events.push('terminate'); }
  }
  const canvas = {
    transferControlToOffscreen() {
      events.push('transfer');
      if (failure === 'transfer') throw new Error('unavailable');
      return {};
    }
  } as HTMLCanvasElement;
  const client = createSchematicRenderWorkerClient({
    canvas, globalRef: { Worker: ProbeWorker } as unknown as typeof globalThis,
    onBackend: value => events.push(value),
    onFailure: () => events.push('fallback')
  });
  return { client, events, worker };
}

test('a blocked drawing worker leaves the original canvas usable', () => {
  const blocked = createClient('construct');
  assert.equal(blocked.client, null);
  assert.deepEqual(blocked.events, ['construct']);
  const unavailable = createClient('transfer');
  assert.equal(unavailable.client, null);
  assert.deepEqual(unavailable.events, ['construct', 'transfer', 'terminate']);
});

test('a drawing failure after transfer requests a fresh canvas exactly once', async () => {
  for (const failure of ['init', 'resize', 'error', 'messageerror', 'reply'] as const) {
    const { client, events, worker } = createClient(failure === 'init' || failure === 'resize' ? failure : undefined);
    assert.ok(client);
    const error = worker.onerror;
    if (failure === 'reply') worker.onmessage?.(new MessageEvent('message', { data: { type: 'error' } }));
    if (failure === 'error') error?.call(worker, new ErrorEvent('error'));
    if (failure === 'messageerror') worker.onmessageerror?.(new MessageEvent('messageerror'));
    if (failure === 'resize') client.setCanvasSize(120, 80);
    await Promise.resolve();
    error?.call(worker, new ErrorEvent('error'));
    client.setCanvasSize(90, 45);
    client.destroy();
    assert.deepEqual(events, ['construct', 'transfer', 'init',
      ...(failure === 'resize' ? ['resize'] : []), 'terminate', 'fallback'], failure);
  }
});

test('late events on a closed drawing worker cannot restart a schematic', async () => {
  const { client, events, worker } = createClient();
  const onmessage = worker.onmessage!;
  onmessage.call(worker, new MessageEvent('message', { data: { type: 'ready', backend: 'canvas2d' } }));
  client!.destroy();
  onmessage.call(worker, new MessageEvent('message', { data: { type: 'error' } }));
  onmessage.call(worker, new MessageEvent('message', { data: { type: 'ready', backend: 'webgl' } }));
  await Promise.resolve();
  assert.deepEqual(events, ['construct', 'transfer', 'init', 'canvas2d', 'terminate']);
});
