import test from 'node:test';
import assert from 'node:assert/strict';
import { createExplorerGraphController } from '../../../../../app/components/explorer/controllers/graph/controller';

function createNoopGraphController(overrides: Record<string, unknown> = {}) {
  return createExplorerGraphController({
    dom: {},
    state: {
      activeTab: 'componentGraphTab',
      components: {
        graph: {
          destroyed: false,
          destroy() {
            this.destroyed = true;
          }
        },
        graphKey: 'k',
        graphSelectedId: 'id',
        graphLastTap: { nodeId: 'n', timeMs: 0 },
        graphLayoutEngine: 'elk',
        graphElkAvailable: true,
        graphLiveValues: new Map(),
        graphHighlightedSignal: null,
        graphShowChildren: true,
        model: null,
        sourceKey: ''
      }
    } as unknown as Parameters<typeof createExplorerGraphController>[0]['state'],
    runtime: {},
    currentComponentGraphFocusNode: () => null,
    currentSelectedComponentNode: () => null,
    renderComponentTree: () => {},
    renderComponentViews: () => {},
    createSchematicElements: () => [],
    signalLiveValueByName: () => null,
    renderComponentLiveSignals: () => {},
    renderComponentConnections: () => {},
    ...overrides
  });
}

test('explorer graph controller resets graph runtime state on destroy', () => {
  const state = {
    activeTab: 'componentGraphTab',
    components: {
      graph: {
        destroyed: false,
        destroy() {
          this.destroyed = true;
        }
      },
      graphKey: 'k',
      graphSelectedId: 'id',
      graphLastTap: { nodeId: 'n', timeMs: 0 },
      graphLayoutEngine: 'elk',
      graphElkAvailable: true,
      graphLiveValues: new Map(),
      graphHighlightedSignal: null,
      graphShowChildren: true,
      model: null,
      sourceKey: ''
    }
  };

  const controller = createNoopGraphController({ state });
  const graphRef = state.components.graph;

  controller.destroyComponentGraph();

  assert.equal(graphRef.destroyed, true);
  assert.equal(state.components.graph, null);
  assert.equal(state.components.graphKey, '');
  assert.equal(state.components.graphSelectedId, null);
  assert.equal(state.components.graphLastTap, null);
  assert.equal(state.components.graphLayoutEngine, 'none');
  assert.equal(state.components.graphElkAvailable, false);
});

test('explorer graph controller validates required callbacks', () => {
  assert.throws(
    () => createNoopGraphController({ renderComponentTree: null }),
    /requires function: renderComponentTree/
  );
});

test('explorer graph controller exposes viewport reset action', () => {
  const controller = createNoopGraphController();
  assert.equal(typeof controller.resetComponentGraphViewport, 'function');
  assert.equal(controller.resetComponentGraphViewport(), false);
});

test('simulation polls update signal values without rebuilding static graph details', () => {
  let traced = false;
  let liveReads = 0;
  let connectionReads = 0;
  let visualReads = 0;
  const focus = { id: 'top' };
  const graph = createNoopGraphController({
    runtime: { sim: { trace_enabled: () => traced } },
    currentSelectedComponentNode() { visualReads++; return focus; },
    currentComponentGraphFocusNode: () => focus,
    renderComponentLiveSignals: () => { liveReads++; },
    renderComponentConnections: () => { connectionReads++; }
  });
  graph.refreshGraphSignals();
  graph.refreshGraphSignals();
  assert.equal(visualReads, 0, 'static wires do not need live updates');
  traced = true;
  graph.refreshGraphSignals();
  assert.equal(visualReads, 1);
  traced = false;
  graph.refreshGraphSignals();
  graph.refreshGraphSignals();
  assert.equal(visualReads, 2, 'remove stale activity once when tracing stops');
  assert.equal(liveReads, 5);
  assert.equal(connectionReads, 0);
});
