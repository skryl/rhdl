import test from 'node:test';
import assert from 'node:assert/strict';

import { bindMemoryBindings } from '../../../../app/components/memory/bindings/bindings';
import { hexByte, parseHexOrDec } from '../../../../app/core/lib/numeric_utils';

type DumpFileLike = { name: string; size: number };
type MockTarget<T extends object = Record<string, never>> = EventTarget & T;

function makeTarget<T extends object = Record<string, never>>(props?: T): MockTarget<T> {
  return Object.assign(new EventTarget(), props ?? ({} as T));
}

function makeDom() {
  return {
    memoryFollowPc: makeTarget({ checked: false }),
    memoryRefreshBtn: makeTarget(),
    memoryDumpAssetTree: makeTarget(),
    memoryDumpAssetPath: makeTarget({ value: '' }),
    memoryDumpLoadBtn: makeTarget(),
    memoryDumpSaveBtn: makeTarget(),
    memorySnapshotSaveBtn: makeTarget(),
    memoryDumpLoadLastBtn: makeTarget(),
    loadKaratekaBtn: makeTarget(),
    memoryResetBtn: makeTarget(),
    memoryResetVector: makeTarget(),
    memoryDumpFile: makeTarget<{ files: DumpFileLike[]; value: string }>({ files: [], value: '' }),
    memoryWriteBtn: makeTarget(),
    memoryStatus: { textContent: '' },
    memoryWriteAddr: { value: '' },
    memoryWriteValue: { value: '' },
    memoryDumpOffset: { value: '' }
  };
}

async function dispatchAndDrain(target: EventTarget, type: string) {
  target.dispatchEvent(new Event(type));
  await Promise.resolve();
  await Promise.resolve();
}

test('bindMemoryBindings wires follow-pc change and supports cleanup', () => {
  const dom = makeDom();
  const calls: Array<[string, ...unknown[]]> = [];
  const runtime = { sim: null };
  const teardown = bindMemoryBindings({
    dom,
    runtime,
    apple2: {
      refreshMemoryView: () => calls.push(['refreshMemoryView']),
      setMemoryDumpStatus: () => calls.push(['setMemoryDumpStatus']),
      loadDumpOrSnapshotFile: async () => {},
      saveMemoryDump: async () => {},
      saveMemorySnapshot: async () => {},
      loadLastSavedDump: async () => {},
      loadKaratekaDump: async () => {},
      resetWithMemoryVectorOverride: async () => {},
      refreshScreen: () => {},
      isUiEnabled: () => false
    },
    store: {
      setMemoryFollowPcState: (value: boolean) => calls.push(['setFollowPc', value])
    },
    util: {
      isSnapshotFileName: () => false,
      parseHexOrDec: () => -1,
      hexByte: () => '00'
    },
    scheduleReduxUxSync: (reason: string) => calls.push(['sync', reason])
  });

  dom.memoryFollowPc.checked = true;
  dom.memoryFollowPc.dispatchEvent(new Event('change'));

  assert.deepEqual(calls, [
    ['setFollowPc', true],
    ['refreshMemoryView'],
    ['sync', 'memoryFollowPc']
  ]);

  teardown();
  dom.memoryFollowPc.checked = false;
  dom.memoryFollowPc.dispatchEvent(new Event('change'));
  assert.equal(calls.length, 3);
});

test('bindMemoryBindings loads selected local dump file when clicking load', async () => {
  const dom = makeDom();
  const selectedFile: DumpFileLike = { name: 'sample.bin', size: 3 };
  dom.memoryDumpFile.files = [selectedFile];
  dom.memoryDumpOffset.value = '0x1000';

  const calls: Array<[string, ...unknown[]]> = [];
  bindMemoryBindings({
    dom,
    runtime: { sim: {} },
    apple2: {
      refreshMemoryView: () => {},
      setMemoryDumpStatus: (msg: string) => calls.push(['status', msg]),
      loadDumpOrSnapshotFile: async (file: DumpFileLike, offsetRaw: string) => calls.push(['file', file, offsetRaw]),
      loadDumpOrSnapshotAssetPath: async (assetPath: string, offsetRaw: string) => calls.push(['asset', assetPath, offsetRaw]),
      saveMemoryDump: async () => {},
      saveMemorySnapshot: async () => {},
      loadLastSavedDump: async () => {},
      loadKaratekaDump: async () => {},
      resetWithMemoryVectorOverride: async () => {},
      refreshScreen: () => {},
      isUiEnabled: () => true
    },
    store: {
      setMemoryFollowPcState: () => {}
    },
    util: {
      isSnapshotFileName: () => false,
      parseHexOrDec: () => -1,
      hexByte: () => '00'
    },
    scheduleReduxUxSync: () => {}
  });

  await dispatchAndDrain(dom.memoryDumpLoadBtn, 'click');
  assert.deepEqual(calls, [['file', selectedFile, '0x1000']]);
});

test('bindMemoryBindings loads selected dump asset path when no local file is selected', async () => {
  const dom = makeDom();
  dom.memoryDumpFile.files = [];
  dom.memoryDumpAssetPath.value = './assets/fixtures/cpu/software/conway_glider_80x24.bin';
  dom.memoryDumpOffset.value = '0x0000';

  const calls: Array<[string, ...unknown[]]> = [];
  bindMemoryBindings({
    dom,
    runtime: { sim: {} },
    apple2: {
      refreshMemoryView: () => {},
      setMemoryDumpStatus: (msg: string) => calls.push(['status', msg]),
      loadDumpOrSnapshotFile: async (file: DumpFileLike, offsetRaw: string) => calls.push(['file', file, offsetRaw]),
      loadDumpOrSnapshotAssetPath: async (assetPath: string, offsetRaw: string) => calls.push(['asset', assetPath, offsetRaw]),
      saveMemoryDump: async () => {},
      saveMemorySnapshot: async () => {},
      loadLastSavedDump: async () => {},
      loadKaratekaDump: async () => {},
      resetWithMemoryVectorOverride: async () => {},
      refreshScreen: () => {},
      isUiEnabled: () => true
    },
    store: {
      setMemoryFollowPcState: () => {}
    },
    util: {
      isSnapshotFileName: () => false,
      parseHexOrDec: () => -1,
      hexByte: () => '00'
    },
    scheduleReduxUxSync: () => {}
  });

  await dispatchAndDrain(dom.memoryDumpLoadBtn, 'click');
  assert.deepEqual(calls, [['asset', './assets/fixtures/cpu/software/conway_glider_80x24.bin', '0x0000']]);
});

test('bindMemoryBindings reports missing selection when neither local file nor asset path is set', async () => {
  const dom = makeDom();
  dom.memoryDumpFile.files = [];
  dom.memoryDumpAssetPath.value = '';

  const calls: string[] = [];
  bindMemoryBindings({
    dom,
    runtime: { sim: {} },
    apple2: {
      refreshMemoryView: () => {},
      setMemoryDumpStatus: (msg: string) => calls.push(msg),
      loadDumpOrSnapshotFile: async () => {},
      loadDumpOrSnapshotAssetPath: async () => {},
      saveMemoryDump: async () => {},
      saveMemorySnapshot: async () => {},
      loadLastSavedDump: async () => {},
      loadKaratekaDump: async () => {},
      resetWithMemoryVectorOverride: async () => {},
      refreshScreen: () => {},
      isUiEnabled: () => true
    },
    store: {
      setMemoryFollowPcState: () => {}
    },
    util: {
      isSnapshotFileName: () => false,
      parseHexOrDec: () => -1,
      hexByte: () => '00'
    },
    scheduleReduxUxSync: () => {}
  });

  await dispatchAndDrain(dom.memoryDumpLoadBtn, 'click');
  assert.deepEqual(calls, ['Select a dump/snapshot file first.']);
});

test('Game Boy writes reject aliased addresses and truncated values without limiting other runners', () => {
  const dom = makeDom();
  const writes: number[][] = [];
  const runtime = {
    gameboy: {} as object | null,
    sim: {
      memory_write_byte(addr: number, value: number) {
        writes.push([addr, value]);
        return addr >= 0x8000;
      }
    }
  };
  bindMemoryBindings({
    dom, runtime, util: { parseHexOrDec, hexByte },
    apple2: { isUiEnabled: () => true, refreshMemoryView() {}, refreshScreen() {} },
    scheduleReduxUxSync() {}
  });
  const write = (addr: string, value: string) => {
    dom.memoryWriteAddr.value = addr;
    dom.memoryWriteValue.value = value;
    dom.memoryWriteBtn.dispatchEvent(new Event('click'));
    return dom.memoryStatus.textContent;
  };

  assert.match(write('0x1C000', '1'), /address/i);
  assert.match(write('0xC000', '256'), /value/i);
  assert.match(write('0xC000z', '0x80'), /address/i);
  assert.deepEqual(writes, []);
  assert.match(write('0xFFFE', '255'), /Wrote \$FF/);
  assert.match(write('0x0100', '1'), /failed/i);
  runtime.gameboy = null;
  assert.match(write('0x80000000', '1'), /Wrote/);
  assert.deepEqual(writes, [[0xfffe, 255], [0x100, 1], [0x80000000, 1]]);
});
