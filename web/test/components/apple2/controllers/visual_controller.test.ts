import test from 'node:test';
import assert from 'node:assert/strict';

import { createApple2VisualController } from '../../../../app/components/apple2/controllers/visual_controller';

function createHarness() {
  const debugCalls: unknown[][] = [];
  const ioCalls: string[] = [];
  const dom = {
    apple2TextScreen: { textContent: '' },
    apple2HiresCanvas: null
  };
  const state = {
    apple2: {
      displayHires: false,
      displayColor: false,
      lastCpuResult: { speaker_toggles: 7 }
    }
  };
  const runtime = {
    sim: null
  };
  const controller = createApple2VisualController({
    dom,
    state,
    runtime,
    isApple2UiEnabled: () => false,
    updateIoToggleUi: () => ioCalls.push('io'),
    renderApple2DebugRows: (...args: unknown[]) => debugCalls.push(args),
    apple2HiresLineAddress: (row: number) => row
  });
  return { controller, dom, debugCalls, ioCalls };
}

test('refreshApple2Screen renders disabled message when runner is unavailable', () => {
  const { controller, dom, ioCalls } = createHarness();
  controller.refreshApple2Screen();
  assert.match(dom.apple2TextScreen.textContent, /Load a runner with memory \+ I\/O support/);
  assert.equal(ioCalls.length, 1);
});

function delayedDisplay() {
  const screen = { textContent: 'previous' };
  const requests: Array<(value: Uint8Array) => void> = [];
  const makeSim = () => ({
    generation: 0,
    readScreen: () => new Promise<Uint8Array>(resolve => requests.push(resolve))
  });
  const runtime = { sim: makeSim() };
  const state = {
    activeTab: 'ioTab',
    apple2: { ioConfig: { display: { mode: 'text', text: { width: 1, height: 1 } } } }
  };
  const { refreshApple2Screen: refresh } = createApple2VisualController({
    dom: { apple2TextScreen: screen }, runtime, state,
    isApple2UiEnabled: () => true, updateIoToggleUi() {}, renderApple2DebugRows() {},
    apple2HiresLineAddress: (row: number) => row
  });
  return { screen, state, runtime, requests, refresh, makeSim };
}

test('coalesce display reads and ignore responses received after leaving I/O', async () => {
  const { screen, state, requests, refresh } = delayedDisplay();
  const pending = refresh();
  for (let i = 0; i < 10; i++) refresh();
  assert.equal(requests.length, 1);
  state.activeTab = 'componentTab';
  requests[0](Uint8Array.of(65));
  await pending;
  assert.equal(screen.textContent, 'previous');
  assert.equal(requests.length, 1);
  state.activeTab = 'ioTab';
  const reopened = refresh();
  requests[1](Uint8Array.of(66));
  await reopened;
  assert.equal(screen.textContent, 'B');
});

test('an older display read cannot overwrite the screen after a reset or machine switch', async () => {
  const { screen, runtime, requests, refresh, makeSim } = delayedDisplay();
  const old = refresh();
  runtime.sim.generation++;
  refresh();
  requests[0](Uint8Array.of(65));
  await old;
  assert.equal(screen.textContent, 'previous');
  assert.equal(requests.length, 2);
  runtime.sim = makeSim();
  const next = refresh();
  requests[2](Uint8Array.of(67));
  await next;
  requests[1](Uint8Array.of(66));
  await Promise.resolve();
  assert.equal(screen.textContent, 'C');
});

test('a paused display mode change replaces a delayed graphics read with one text read', async () => {
  const requests: Array<{ start: number; size: number; mapped: boolean; resolve: (bytes: Uint8Array) => void }> = [];
  const sim = {
    readScreen: (start: number, size: number, mapped: boolean) =>
      new Promise<Uint8Array>(resolve => requests.push({ start, size, mapped, resolve }))
  };
  const screen = { textContent: 'previous' };
  const state = {
    activeTab: 'ioTab',
    apple2: { displayHires: true, ioConfig: { display: { mode: 'apple2' } } }
  };
  let paints = 0;
  const { refreshApple2Screen: refresh } = createApple2VisualController({
    dom: {
      apple2TextScreen: screen,
      apple2HiresCanvas: { getContext() { paints++; return null; } }
    },
    runtime: { sim }, state, isApple2UiEnabled: () => true,
    updateIoToggleUi() {}, renderApple2DebugRows() {}, apple2HiresLineAddress: () => 0
  });
  const graphics = refresh();
  state.apple2.displayHires = false;
  refresh();
  refresh();
  requests[0].resolve(new Uint8Array(0x2000));
  await graphics;
  assert.equal(paints, 0);
  assert.deepEqual(requests.map(({ start, size, mapped }) => [start, size, mapped]), [
    [0x2000, 0x2000, false], [0x400, 0x400, true]
  ]);
  requests[1].resolve(Uint8Array.of(65));
  await Promise.resolve();
  assert.ok(screen.textContent.startsWith('A'));
});

test('a stationary text display leaves the DOM alone until a character changes', () => {
  let writes = 0;
  let value = '';
  const screen = {
    get textContent() { return value; },
    set textContent(text: string) { writes++; value = text; }
  };
  const byte = Uint8Array.of(65);
  const { refreshApple2Screen: refresh } = createApple2VisualController({
    dom: { apple2TextScreen: screen }, runtime: { sim: { memory_read: () => byte } },
    state: { apple2: { ioConfig: { display: { mode: 'text', text: { width: 1, height: 1 } } } } },
    isApple2UiEnabled: () => true, updateIoToggleUi() {}, renderApple2DebugRows() {}, apple2HiresLineAddress: () => 0
  });
  refresh();
  refresh();
  assert.equal(writes, 1);
  byte[0] = 66;
  refresh();
  assert.equal(writes, 2);
  assert.equal(value, 'B');
});

test('refreshApple2Debug renders disabled placeholder when runner is unavailable', () => {
  const { controller, debugCalls } = createHarness();
  controller.refreshApple2Debug();
  const call = debugCalls[0] as [unknown, unknown, unknown, unknown];
  assert.equal(debugCalls.length, 1);
  assert.equal(Array.isArray(call[1]), true);
  assert.equal((call[1] as unknown[]).length, 0);
  assert.match(String(call[2] || ''), /Speaker toggles/);
  assert.equal(call[3], false);
});

test('refreshApple2Screen renders UART mode output when configured', () => {
  let uartReadArgs: [number, number] | null = null;
  const uartBytes = new Uint8Array([65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76]);
  const controllerConfig = {
    dom: {
      apple2TextScreen: { textContent: '' },
      apple2HiresCanvas: null
    },
    state: {
      apple2: {
        displayHires: false,
        displayColor: false,
        lastCpuResult: { speaker_toggles: 7 },
        ioConfig: {
          display: {
            mode: 'uart',
            text: {
              width: 4,
              height: 2,
              rowStride: 4,
              charMask: 255,
              asciiMin: 32,
              asciiMax: 126
            }
          }
        }
      }
    },
    runtime: {
      sim: {
        runner_riscv_uart_tx_len: () => uartBytes.length,
        runner_riscv_uart_tx_bytes: (offset = 0, length = uartBytes.length) => {
          uartReadArgs = [offset, length];
          return uartBytes.slice(offset, offset + length);
        }
      }
    },
    isApple2UiEnabled: () => true,
    ioCalls: [] as string[]
  };
  const controller = createApple2VisualController({
    dom: controllerConfig.dom,
    state: controllerConfig.state,
    runtime: controllerConfig.runtime,
    isApple2UiEnabled: controllerConfig.isApple2UiEnabled,
    updateIoToggleUi: () => controllerConfig.ioCalls.push('io'),
    renderApple2DebugRows: () => {},
    apple2HiresLineAddress: (row: number) => row
  });

  controller.refreshApple2Screen();
  assert.deepEqual(uartReadArgs, [4, 8]);
  assert.equal(controllerConfig.dom.apple2TextScreen.textContent, 'EFGH\nIJKL');
});

test('refreshApple2Screen renders UART CR/LF as line breaks', () => {
  const uartBytes = new Uint8Array([97, 98, 99, 13, 10, 100, 101, 102]);
  const dom = {
    apple2TextScreen: { textContent: '' },
    apple2HiresCanvas: null
  };
  const state = {
    apple2: {
      displayHires: false,
      displayColor: false,
      lastCpuResult: { speaker_toggles: 0 },
      ioConfig: {
        display: {
          mode: 'uart',
          text: {
            width: 8,
            height: 2,
            charMask: 255,
            asciiMin: 32,
            asciiMax: 126
          }
        }
      }
    }
  };
  const runtime = {
    sim: {
      runner_riscv_uart_tx_len: () => uartBytes.length,
      runner_riscv_uart_tx_bytes: () => uartBytes
    }
  };

  const controller = createApple2VisualController({
    dom,
    state,
    runtime,
    isApple2UiEnabled: () => true,
    updateIoToggleUi: () => {},
    renderApple2DebugRows: () => {},
    apple2HiresLineAddress: (row: number) => row
  });

  controller.refreshApple2Screen();
  assert.equal(dom.apple2TextScreen.textContent, 'abc     \ndef     ');
});
