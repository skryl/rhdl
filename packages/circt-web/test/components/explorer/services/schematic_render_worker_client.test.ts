import test from 'node:test';
import assert from 'node:assert/strict';
import { createSchematicRenderWorkerClient } from '../../../../app/components/explorer/services/schematic_render_worker_client';
import type { RenderList, ThemePalette } from '../../../../app/components/explorer/lib/types';
import { getThemePalette } from '../../../../app/components/explorer/renderers/themes';
import { SchematicActivity } from '../../../../app/components/explorer/renderers/schematic_activity';

function createClient(failure?: 'construct' | 'transfer' | 'init' | 'resize') {
  const events: string[] = [];
  const renders: { renderList?: RenderList; activity?: Uint8Array; palette: ThemePalette }[] = [];
  let worker!: Worker;
  class ProbeWorker {
    constructor() {
      events.push('construct');
      if (failure === 'construct') throw new Error('blocked');
      worker = this as unknown as Worker;
    }

    postMessage(message: { type: string; palette: ThemePalette }) {
      const { type } = message;
      events.push(type);
      if (type === 'render') renders.push(structuredClone(message));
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
  return { client, events, worker, renders };
}

test('only a new or rerouted diagram sends geometry to the drawing worker', () => {
  const { client, renders } = createClient();
  assert.ok(client);
  const list: RenderList = {
    symbols: [], nets: [{ id: 'n' }], pins: [{ id: 'p' }],
    wires: [{ id: 'w', sourceId: 'n', targetId: 'p' }], byId: new Map()
  };
  const render = () => client.render(list, { x: 0, y: 0, scale: 1 }, getThemePalette());
  render();
  list.pins[0].active = true;
  list.nets[0].toggled = true;
  list.wires[0].selected = true;
  render();
  list.pins[0].active = false;
  render();
  assert.ok(renders[0].renderList);
  assert.equal(renders[1].renderList, undefined);
  assert.equal(renders[1].activity?.length, 3);
  assert.notDeepEqual(renders[1].activity, renders[2].activity);
  list.wires[0].bendPoints = [{ x: 3, y: 4 }, { x: 6, y: 4 }];
  client.invalidateLayout();
  render();
  assert.deepEqual(renders[3].renderList?.wires, list.wires);
  client.render({ ...list, wires: [] }, { x: 0, y: 0, scale: 2 }, getThemePalette());
  assert.deepEqual(renders[4].renderList?.wires, []);
  client.destroy();
});

test('a blocked drawing worker leaves the original canvas usable', () => {
  const blocked = createClient('construct');
  assert.equal(blocked.client, null);
  assert.deepEqual(blocked.events, ['construct']);
  const unavailable = createClient('transfer');
  assert.equal(unavailable.client, null);
  assert.deepEqual(unavailable.events, ['construct', 'transfer', 'terminate']);
});

test('the worker applies and clears all combinations of wire, net and pin activity', () => {
  const layout: RenderList = {
    symbols: [], nets: [{ id: 'a' }], pins: [{ id: 'b' }], wires: [{ id: 'c' }], byId: new Map()
  };
  layout.byId.set('b', layout.pins[0]);
  const page = new SchematicActivity(layout);
  const worker = new SchematicActivity(structuredClone(layout));
  for (let i = 0; i <= 8; i++) {
    for (const [index, el] of [layout.nets[0], layout.pins[0], layout.wires[0]].entries()) {
      const value = (i + index) % 8;
      el.active = !!(value & 1);
      el.toggled = !!(value & 2);
      el.selected = !!(value & 4);
    }
    worker.apply(page.snapshot());
    assert.deepEqual(worker.layout, layout);
    assert.equal(worker.layout.byId.get('b'), worker.layout.pins[0]);
  }
  assert.throws(() => worker.apply(new Uint8Array(1)), /does not match layout/);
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
