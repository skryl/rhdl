import test from 'node:test';
import assert from 'node:assert/strict';
import { buildElkGraph, applyElkResult, elkPortLayoutOptions, runElkLayout, toElkPortSide } from '../../../../app/components/explorer/renderers/elk_layout_adapter';

type BendableWire = { id: string; bendPoints?: Array<{ x: number; y: number }> };

function makeRenderList() {
  return {
    symbols: [
      { id: 'sym:cpu', type: 'focus', x: 0, y: 0, width: 228, height: 94 },
      { id: 'sym:alu', type: 'component', x: 0, y: 0, width: 178, height: 72 }
    ],
    pins: [
      { id: 'pin:cpu:clk', symbolId: 'sym:cpu', side: 'left', order: 0, width: 14, height: 10, x: 0, y: 0 },
      { id: 'pin:cpu:data', symbolId: 'sym:cpu', side: 'right', order: 0, width: 14, height: 10, x: 0, y: 0 },
      { id: 'pin:alu:a', symbolId: 'sym:alu', side: 'left', order: 0, width: 14, height: 10, x: 0, y: 0 }
    ],
    nets: [
      { id: 'net:clk', x: 0, y: 0, width: 52, height: 18 }
    ],
    wires: [
      { id: 'w1', sourceId: 'pin:cpu:clk', targetId: 'net:clk' },
      { id: 'w2', sourceId: 'net:clk', targetId: 'pin:alu:a' }
    ],
    byId: new Map()
  };
}

test('elkPortLayoutOptions returns expected algorithm and direction', () => {
  const opts = elkPortLayoutOptions();
  assert.equal(opts.algorithm, 'layered');
  assert.equal(opts['elk.direction'], 'RIGHT');
  assert.equal(opts['elk.edgeRouting'], 'ORTHOGONAL');
});

test('replacing the schematic cancels its pending layout without starting a local layout', async t => {
  const previousWorker = globalThis.Worker;
  const previousDocument = globalThis.document;
  t.after(() => {
    globalThis.Worker = previousWorker;
    globalThis.document = previousDocument;
  });
  globalThis.document = { baseURI: 'https://example.com/rhdl/' } as Document;
  const calls: string[] = [];
  globalThis.Worker = class {
    constructor(url: string) { calls.push(url); }
    postMessage(message: { cmd: string }) { calls.push(message.cmd); }
    terminate() { calls.push('terminate'); }
  } as unknown as typeof Worker;
  const list = makeRenderList();
  const abort = new AbortController();
  const layout = runElkLayout(list, abort.signal);
  abort.abort();
  await layout;
  await runElkLayout(list, abort.signal);
  assert.deepEqual(calls, [
    'https://example.com/rhdl/assets/pkg/elk-worker.min.js', 'register', 'layout', 'terminate'
  ]);
  assert.deepEqual(list, makeRenderList());
});

test('toElkPortSide maps sides correctly', () => {
  assert.equal(toElkPortSide('left'), 'WEST');
  assert.equal(toElkPortSide('right'), 'EAST');
  assert.equal(toElkPortSide('top'), 'NORTH');
  assert.equal(toElkPortSide('bottom'), 'SOUTH');
  assert.equal(toElkPortSide('unknown'), 'WEST');
  assert.equal(toElkPortSide(''), 'WEST');
});

test('buildElkGraph creates children for symbols and nets', () => {
  const rl = makeRenderList();
  const graph = buildElkGraph(rl);

  assert.equal(graph.id, 'root');
  assert.ok(Array.isArray(graph.children));
  // 2 symbols + 1 net = 3 children
  assert.equal(graph.children.length, 3);

  const cpuChild = graph.children.find(c => c.id === 'sym:cpu');
  assert.ok(cpuChild);
  assert.equal(cpuChild.width, 228);
  assert.equal(cpuChild.height, 94);
});

test('buildElkGraph includes ports on symbol children', () => {
  const rl = makeRenderList();
  const graph = buildElkGraph(rl);

  const cpuChild = graph.children.find(c => c.id === 'sym:cpu')!;
  assert.ok(Array.isArray(cpuChild.ports));
  assert.equal(cpuChild.ports.length, 2); // clk + data

  const clkPort = cpuChild.ports.find(p => p.id === 'pin:cpu:clk')!;
  assert.ok(clkPort);
  assert.equal(clkPort.layoutOptions?.['elk.port.side'], 'WEST');
});

test('buildElkGraph includes edges for wires', () => {
  const rl = makeRenderList();
  const graph = buildElkGraph(rl);

  assert.ok(Array.isArray(graph.edges));
  assert.equal(graph.edges.length, 2);
  assert.deepEqual(graph.edges[0].sources, ['pin:cpu:clk']);
  assert.deepEqual(graph.edges[0].targets, ['net:clk']);
});

test('buildElkGraph includes layout options', () => {
  const rl = makeRenderList();
  const graph = buildElkGraph(rl);

  assert.equal(graph.layoutOptions.algorithm, 'layered');
  assert.equal(graph.layoutOptions['elk.direction'], 'RIGHT');
});

test('applyElkResult positions symbols, pins, and nets', () => {
  const rl = makeRenderList();
  // populate byId
  for (const s of rl.symbols) rl.byId.set(s.id, s);
  for (const p of rl.pins) rl.byId.set(p.id, p);
  for (const n of rl.nets) rl.byId.set(n.id, n);

  const elkResult = {
    children: [
      {
        id: 'sym:cpu', x: 100, y: 50, width: 228, height: 94,
        ports: [
          { id: 'pin:cpu:clk', x: 0, y: 20, width: 14, height: 10 },
          { id: 'pin:cpu:data', x: 214, y: 40, width: 14, height: 10 }
        ]
      },
      {
        id: 'sym:alu', x: 400, y: 50, width: 178, height: 72,
        ports: [
          { id: 'pin:alu:a', x: 0, y: 16, width: 14, height: 10 }
        ]
      },
      { id: 'net:clk', x: 300, y: 80, width: 52, height: 18 }
    ]
  };

  applyElkResult(rl, elkResult);

  const cpu = rl.symbols.find(s => s.id === 'sym:cpu')!;
  assert.equal(cpu.x, 100 + 228 * 0.5);
  assert.equal(cpu.y, 50 + 94 * 0.5);

  const clkPin = rl.pins.find(p => p.id === 'pin:cpu:clk')!;
  assert.equal(clkPin.x, 100 + 0 + 14 * 0.5);
  assert.equal(clkPin.y, 50 + 20 + 10 * 0.5);

  const net = rl.nets.find(n => n.id === 'net:clk')!;
  assert.equal(net.x, 300 + 52 * 0.5);
  assert.equal(net.y, 80 + 18 * 0.5);
});

test('applyElkResult handles null gracefully', () => {
  const rl = makeRenderList();
  applyElkResult(rl, null as unknown as Parameters<typeof applyElkResult>[1]);
  applyElkResult(rl, {});
  applyElkResult(rl, { children: null } as unknown as Parameters<typeof applyElkResult>[1]);
  // should not throw
});

test('applyElkResult extracts edge bend points onto wires', () => {
  const rl = makeRenderList();
  for (const s of rl.symbols) rl.byId.set(s.id, s);
  for (const p of rl.pins) rl.byId.set(p.id, p);
  for (const n of rl.nets) rl.byId.set(n.id, n);
  for (const w of rl.wires) rl.byId.set(w.id, w);

  const elkResult = {
    children: [
      {
        id: 'sym:cpu', x: 100, y: 50, width: 228, height: 94,
        ports: [
          { id: 'pin:cpu:clk', x: 0, y: 20, width: 14, height: 10 },
          { id: 'pin:cpu:data', x: 214, y: 40, width: 14, height: 10 }
        ]
      },
      {
        id: 'sym:alu', x: 400, y: 50, width: 178, height: 72,
        ports: [
          { id: 'pin:alu:a', x: 0, y: 16, width: 14, height: 10 }
        ]
      },
      { id: 'net:clk', x: 300, y: 80, width: 52, height: 18 }
    ],
    edges: [
      {
        id: 'w1',
        sections: [
          {
            startPoint: { x: 114, y: 75 },
            endPoint: { x: 300, y: 89 },
            bendPoints: [
              { x: 200, y: 75 },
              { x: 200, y: 89 }
            ]
          }
        ]
      },
      {
        id: 'w2',
        sections: [
          {
            startPoint: { x: 352, y: 89 },
            endPoint: { x: 400, y: 71 },
            bendPoints: [
              { x: 370, y: 89 },
              { x: 370, y: 71 }
            ]
          }
        ]
      }
    ]
  };

  applyElkResult(rl, elkResult);

  const w1 = rl.wires.find(w => w.id === 'w1') as BendableWire | undefined;
  assert.ok(w1);
  assert.ok(Array.isArray(w1.bendPoints), 'wire should have bendPoints array');
  assert.equal(w1.bendPoints.length, 4, 'should have startPoint + 2 bends + endPoint');
  assert.deepEqual(w1.bendPoints[0], { x: 114, y: 75 });
  assert.deepEqual(w1.bendPoints[1], { x: 200, y: 75 });
  assert.deepEqual(w1.bendPoints[2], { x: 200, y: 89 });
  assert.deepEqual(w1.bendPoints[3], { x: 300, y: 89 });

  const w2 = rl.wires.find(w => w.id === 'w2') as BendableWire | undefined;
  assert.ok(w2);
  assert.ok(Array.isArray(w2.bendPoints));
  assert.equal(w2.bendPoints.length, 4);
});

test('applyElkResult handles edges with no bend points', () => {
  const rl = makeRenderList();
  for (const s of rl.symbols) rl.byId.set(s.id, s);
  for (const p of rl.pins) rl.byId.set(p.id, p);
  for (const n of rl.nets) rl.byId.set(n.id, n);
  for (const w of rl.wires) rl.byId.set(w.id, w);

  const elkResult = {
    children: [
      { id: 'sym:cpu', x: 100, y: 50, width: 228, height: 94, ports: [] },
      { id: 'sym:alu', x: 400, y: 50, width: 178, height: 72, ports: [] },
      { id: 'net:clk', x: 300, y: 80, width: 52, height: 18 }
    ],
    edges: [
      {
        id: 'w1',
        sections: [
          {
            startPoint: { x: 114, y: 75 },
            endPoint: { x: 300, y: 89 }
          }
        ]
      }
    ]
  };

  applyElkResult(rl, elkResult);

  const w1 = rl.wires.find(w => w.id === 'w1') as BendableWire | undefined;
  assert.ok(w1);
  assert.ok(Array.isArray(w1.bendPoints));
  assert.equal(w1.bendPoints.length, 2, 'should have startPoint + endPoint only');
  assert.deepEqual(w1.bendPoints[0], { x: 114, y: 75 });
  assert.deepEqual(w1.bendPoints[1], { x: 300, y: 89 });
});

test('applyElkResult ignores edges with missing sections', () => {
  const rl = makeRenderList();
  for (const w of rl.wires) rl.byId.set(w.id, w);

  const elkResult = {
    children: [],
    edges: [
      { id: 'w1' },
      { id: 'w2', sections: [] }
    ]
  };

  applyElkResult(rl, elkResult);

  const w1 = rl.wires.find(w => w.id === 'w1') as BendableWire | undefined;
  assert.ok(w1);
  assert.equal(w1.bendPoints, undefined, 'no sections means no bendPoints set');
});
