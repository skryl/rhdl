import test from 'node:test';
import assert from 'node:assert/strict';
import { createApple2UiStateService } from '../../../../app/components/apple2/services/ui_state_service';

test('apple2 ui state service updates toggles and status fields', () => {
  const calls: string[] = [];
  const dom = {
    toggleHires: { checked: false, disabled: true },
    toggleColor: { checked: false, disabled: true },
    toggleSound: { checked: false, disabled: true },
    apple2TextScreen: { hidden: false },
    apple2HiresCanvas: { hidden: true },
    memoryDumpStatus: { textContent: '' },
    memoryResetVector: { value: '' }
  };
  const state = {
    apple2: {
      enabled: true,
      displayHires: true,
      displayColor: true,
      soundEnabled: false
    }
  };
  const runtime = { sim: { runner_kind: () => 'apple2' } };
  const service = createApple2UiStateService({
    dom,
    state,
    runtime,
    parsePcLiteral: (value: unknown) => Number.parseInt(String(value).replace(/^0x/i, ''), 16),
    hexWord: (value: unknown) => Number(value).toString(16).toUpperCase().padStart(4, '0'),
    refreshApple2Screen: () => calls.push('screen'),
    refreshApple2Debug: () => calls.push('debug'),
    refreshMemoryView: () => calls.push('memory'),
    refreshWatchTable: () => calls.push('watch'),
    refreshStatus: () => calls.push('status')
  });

  assert.equal(service.isApple2UiEnabled(), true);
  service.updateIoToggleUi();
  assert.equal(dom.toggleHires.checked, true);
  assert.equal(dom.toggleHires.disabled, false);
  assert.equal(dom.toggleColor.disabled, false);
  assert.equal(dom.apple2TextScreen.hidden, true);
  assert.equal(dom.apple2HiresCanvas.hidden, false);

  service.setMemoryDumpStatus('ok');
  assert.equal(dom.memoryDumpStatus.textContent, 'ok');

  service.setMemoryResetVectorInput('0xB82A');
  assert.equal(dom.memoryResetVector.value, '0xB82A');

  service.refreshApple2UiState();
  assert.deepEqual(calls, ['screen', 'debug', 'memory', 'watch', 'status']);
});

test('Game Boy leaves RAM editing enabled and restores dump controls on runner change', () => {
  const dumpActions = {
    memoryDumpFile: { disabled: false }, memoryDumpAssetPath: { disabled: false },
    memoryDumpOffset: { disabled: false }, memoryDumpLoadBtn: { disabled: false },
    memoryDumpSaveBtn: { disabled: false }, memorySnapshotSaveBtn: { disabled: false },
    memoryDumpLoadLastBtn: { disabled: false }, loadKaratekaBtn: { disabled: false },
    memoryResetVector: { disabled: false }, memoryResetBtn: { disabled: false }
  };
  const dom = {
    ...dumpActions, memoryDumpStatus: { textContent: '' }, memoryDumpAssetTree: { inert: false },
    memoryRefreshBtn: { disabled: false }, memoryWriteBtn: { disabled: false }
  };
  const state = { apple2: { enabled: true, ioConfig: { api: 'apple2' } } };
  const noop = () => {};
  const service = createApple2UiStateService({
    dom, state, runtime: { sim: {} }, parsePcLiteral: noop, hexWord: noop,
    refreshApple2Screen: noop, refreshApple2Debug: noop, refreshMemoryView: noop,
    refreshWatchTable: noop, refreshStatus: noop
  });

  dom.memoryDumpLoadBtn.disabled = true;
  service.updateIoToggleUi();
  assert.equal(dom.memoryDumpLoadBtn.disabled, true);
  state.apple2.ioConfig.api = 'gameboy';
  service.updateIoToggleUi();
  for (const [name, control] of Object.entries(dumpActions)) assert.equal(control.disabled, true, name);
  assert.equal(dom.memoryDumpAssetTree.inert, true);
  assert.equal(dom.memoryWriteBtn.disabled, false);
  assert.equal(dom.memoryRefreshBtn.disabled, false);
  assert.match(dom.memoryDumpStatus.textContent, /Game Boy/);

  state.apple2.ioConfig.api = 'apple2';
  service.updateIoToggleUi();
  for (const [name, control] of Object.entries(dumpActions)) {
    assert.equal(control.disabled, name === 'memoryDumpLoadBtn', name);
  }
  assert.equal(dom.memoryDumpAssetTree.inert, false);
  assert.equal(dom.memoryDumpStatus.textContent, '');
});

test('a running Game Boy refreshes the controls only when their values change', () => {
  const writes: string[] = [];
  const element = () => new Proxy({ checked: false, disabled: false, hidden: false }, {
    set(target, key, value) {
      writes.push(String(key));
      return Reflect.set(target, key, value);
    }
  });
  const dom = {
    toggleHires: element(), toggleColor: element(), toggleSound: element(),
    apple2TextScreen: element(), apple2HiresCanvas: element()
  };
  const state = { apple2: { enabled: true, ioConfig: { api: 'gameboy', display: { mode: 'gameboy' } } } };
  const noop = () => {};
  const service = createApple2UiStateService({
    dom, state, runtime: { sim: {} }, parsePcLiteral: noop, hexWord: noop,
    refreshApple2Screen: noop, refreshApple2Debug: noop, refreshMemoryView: noop,
    refreshWatchTable: noop, refreshStatus: noop
  });
  service.updateIoToggleUi();
  assert.equal(dom.apple2TextScreen.hidden, true);
  writes.length = 0;
  service.updateIoToggleUi();
  assert.deepEqual(writes, []);
  state.apple2.ioConfig.display.mode = 'text';
  service.updateIoToggleUi();
  assert.equal(dom.apple2TextScreen.hidden, false);
  assert.deepEqual(writes, ['hidden']);
});
