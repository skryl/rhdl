import test from 'node:test';
import assert from 'node:assert/strict';

import { bindCoreBindings } from '../../../../app/components/shell/bindings/app_bindings';

function makeTarget(extra: Record<string, unknown> = {}) {
  return Object.assign(new EventTarget(), extra);
}

function makeDom() {
  return {
    loadRunnerBtn: makeTarget({ disabled: false }),
    runnerStatus: { textContent: 'Runner not initialized' },
    sidebarToggleBtn: makeTarget(),
    terminalToggleBtn: makeTarget(),
    terminalResizeHandle: makeTarget(),
    terminalPanel: {
      style: {},
      getBoundingClientRect: () => ({ height: 400 })
    },
    terminalOutput: makeTarget(),
    themeSelect: makeTarget({ value: 'shenzhen' }),
    backendSelect: makeTarget({ value: 'interpreter', disabled: false }),
    simStatus: { textContent: '' },
    backendStatus: { textContent: '' },
    runnerSelect: makeTarget({ value: 'generic', disabled: false }),
    loadSampleBtn: makeTarget(),
    sampleSelect: makeTarget({ value: '' }),
    irJson: { value: '' },
    tabButtons: []
  };
}

type BindingOverrides = { loadPresetDeferred?: boolean } & Record<string, unknown>;

function makeBindings(dom: ReturnType<typeof makeDom>, overrides: BindingOverrides = {}) {
  const state = {
    sidebarCollapsed: false,
    terminalOpen: true,
    backend: 'interpreter',
    terminal: { uartPassthrough: false }
  };

  const calls: Array<[string, ...unknown[]]> = [];
  let resolveLoad: (() => void) | undefined;
  let loadPromise: Promise<void> = Promise.resolve();

  const runner = {
    loadPreset: () => loadPromise,
    getPreset: (id: string) => ({ id, preferredBackend: '' }),
    updateIrSourceVisibility: () => calls.push(['updateIrSourceVisibility']),
    currentPreset: () => ({ usesManualIr: false }),
    ensureBackendInstance: async () => {},
    loadBundle: async () => ({
      simJson: '{}',
      explorerJson: '{}',
      explorerMeta: null,
      sourceBundle: null,
      schematicBundle: null
    }),
    loadSample: () => calls.push(['loadSample'])
  };

  const store = {
    setRunnerPresetState: (value: string) => calls.push(['setRunnerPresetState', value]),
    setBackendState: (value: string) => {
      state.backend = value;
      calls.push(['setBackendState', value]);
    }
  };

  const shell = {
    setSidebarCollapsed: () => {},
    setTerminalOpen: () => {},
    submitTerminalInput: async () => {},
    terminalHistoryNavigate: () => {},
    terminalBackspaceInput: () => {},
    terminalFocusInput: () => {},
    terminalAppendInput: () => {},
    applyTheme: () => {},
    setActiveTab: () => {}
  };

  const util = {
    getBackendDef: (id: string) => ({ id, label: id })
  };

  const base = {
    dom,
    state,
    shell,
    runner,
    sim: {
      refreshStatus: () => calls.push(['refreshStatus']),
      initializeSimulator: async () => {}
    },
    apple2: {
      queueKey: () => {},
      refreshMemoryView: () => {}
    },
    components: {
      refreshExplorer: () => {}
    },
    store,
    util,
    log: () => {}
  };

  if (overrides.loadPresetDeferred) {
    loadPromise = new Promise((resolve) => {
      resolveLoad = resolve;
    });
  }

  Object.assign(base, overrides);

  const teardown = bindCoreBindings(base);
  return { teardown, calls, state, resolveLoad };
}

test('loading a preset locks both selectors until its worker has started', async () => {
  const dom = makeDom();
  const { resolveLoad } = makeBindings(dom, { loadPresetDeferred: true });

  dom.loadRunnerBtn.dispatchEvent(new Event('click'));
  await Promise.resolve();

  assert.equal(dom.loadRunnerBtn.disabled, true);
  assert.equal(dom.runnerSelect.disabled, true);
  assert.equal(dom.backendSelect.disabled, true);
  assert.equal(dom.runnerStatus.textContent, 'Loading...');

  assert.ok(resolveLoad);
  resolveLoad();
  await new Promise((resolve) => setTimeout(resolve, 0));
  await Promise.resolve();

  assert.equal(dom.loadRunnerBtn.disabled, false);
  assert.equal(dom.runnerSelect.disabled, false);
  assert.equal(dom.backendSelect.disabled, false);
});

test('a failed backend switch releases all three controls', async () => {
  const dom = makeDom();
  const { teardown } = makeBindings(dom, {
    runner: { ensureBackendInstance: async () => { throw new Error('module unavailable'); } }
  });
  dom.backendSelect.value = 'compiler';
  dom.backendSelect.dispatchEvent(new Event('change'));
  const controls = [dom.runnerSelect, dom.backendSelect, dom.loadRunnerBtn];
  assert.ok(controls.every(el => el.disabled));
  await Promise.resolve();
  assert.match(dom.simStatus.textContent, /module unavailable/);
  assert.ok(controls.every(el => !el.disabled));
  teardown();
});

test('runner selection applies preferred backend to backend selector and store state', () => {
  const dom = makeDom();
  const calls: Array<[string, ...unknown[]]> = [];
  const { teardown } = makeBindings(dom, {
    runner: {
      loadPreset: async () => {},
      getPreset: (id: string) => ({ id, preferredBackend: 'compiler' }),
      updateIrSourceVisibility: () => calls.push(['updateIrSourceVisibility']),
      currentPreset: () => ({ usesManualIr: false }),
      ensureBackendInstance: async () => {},
      loadBundle: async () => ({
        simJson: '{}',
        explorerJson: '{}',
        explorerMeta: null,
        sourceBundle: null,
        schematicBundle: null
      }),
      loadSample: () => {}
    },
    store: {
      setRunnerPresetState: (value: string) => calls.push(['setRunnerPresetState', value]),
      setBackendState: (value: string) => calls.push(['setBackendState', value])
    },
    sim: {
      refreshStatus: () => calls.push(['refreshStatus']),
      initializeSimulator: async () => {}
    }
  });

  dom.runnerSelect.value = 'riscv';
  dom.runnerSelect.dispatchEvent(new Event('change'));

  assert.equal(dom.backendSelect.value, 'compiler');
  assert.deepEqual(calls, [
    ['setRunnerPresetState', 'riscv'],
    ['setBackendState', 'compiler'],
    ['updateIrSourceVisibility'],
    ['refreshStatus']
  ]);

  teardown();
});

test('an explicit backend selection survives a runner change', async () => {
  const dom = makeDom();
  const { teardown, state } = makeBindings(dom, {
    runtime: { instance: {} },
    runner: {
      getPreset: (id: string) => ({ id, preferredBackend: 'compiler', arcilatorWasmPath: 'rv.wasm' }),
      updateIrSourceVisibility: () => {},
      ensureBackendInstance: async () => {}
    }
  });
  dom.backendSelect.value = 'arcilator';
  dom.backendSelect.dispatchEvent(new Event('change'));
  await Promise.resolve();
  dom.runnerSelect.value = 'riscv';
  dom.runnerSelect.dispatchEvent(new Event('change'));
  assert.equal(dom.backendSelect.value, 'arcilator');
  assert.equal(state.backend, 'arcilator');
  teardown();
});
