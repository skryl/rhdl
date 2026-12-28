import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  buildRenderList, buildSpatialIndex, SchematicActivity, updateRenderActivity
} from '@circt/visualizer';

function layout() {
  const signal = { signalName: 'out', liveName: 'top.out', valueKey: 'output' };
  return buildRenderList([
    { data: { id: 'n', nodeRole: 'net', ...signal }, classes: 'schem-net' },
    { data: { id: 'p', nodeRole: 'pin', ...signal }, classes: 'schem-pin' },
    { data: { id: 'w', source: 'p', target: 'n', ...signal }, classes: 'schem-wire' }
  ]);
}

test('a frontend can replay wire, pin and net changes in a renderer without sharing model objects', () => {
  const model = layout();
  const worker = new SchematicActivity(layout());
  const samples = updateRenderActivity({
    renderList: model,
    signalLiveValueByName: name => name === 'top.out' ? 1 : 0,
    toBigInt: BigInt,
    highlightedSignal: { signalName: 'out', liveName: null },
    previousValues: new Map([['output', '0']])
  });
  assert.equal(samples.get('output'), '1');
  const flags = new SchematicActivity(model).snapshot();
  assert.deepEqual([...flags], [7, 7, 7]);
  worker.apply(flags);
  assert.equal(worker.layout.nets[0].active, true);
  assert.equal(worker.layout.pins[0].selected, true);
  assert.equal(worker.layout.wires[0].toggled, true);
  assert.throws(() => worker.apply(flags.slice(1)), /does not match layout/);
});

test('a frontend can identify a pin without DOM or a simulator', () => {
  const model = layout();
  const index = buildSpatialIndex(model);
  assert.equal(index.queryPoint(0, 0), model.byId.get('p'));
  assert.equal(index.queryPoint(20, 0), model.byId.get('n'));
  assert.equal(index.queryPoint(100, 100), null);
});
