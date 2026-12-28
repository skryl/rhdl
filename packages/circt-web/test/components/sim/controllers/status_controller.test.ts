import test from 'node:test';
import assert from 'node:assert/strict';

import { createSimStatusController } from '../../../../app/components/sim/controllers/status_controller';

type StatusTestSim = {
  signal_count: () => number;
  reg_count: () => number;
  clock_mode: () => string;
  trace_enabled: () => boolean;
  trace_change_count: () => number;
  runner_kind: () => string;
  features: {
    hasSignalIndex: boolean;
    hasLiveTrace: boolean;
  };
};

function createHarness() {
  const scheduleCalls: string[] = [];
  const ioCalls: string[] = [];
  const dom = {
    clockSignal: { value: '__none__' },
    simStatus: { textContent: '' },
    traceStatus: { textContent: '' },
    backendStatus: { textContent: '' },
    runnerStatus: { textContent: '' },
    apple2KeyStatus: { textContent: '' }
  };
  const state = {
    backend: 'compiler',
    cycle: 123,
    running: false,
    apple2: { keyQueue: [1, 2] }
  };
  const runtime: {
    sim: StatusTestSim | null;
    irMeta: null;
    throughput: { cyclesPerSecond: number };
  } = {
    sim: null,
    irMeta: null,
    throughput: {
      cyclesPerSecond: 14000
    }
  };
  const controller = createSimStatusController({
    dom,
    state,
    runtime,
    getBackendDef: () => ({ id: 'compiler', label: 'Compiler (AOT)' }),
    currentRunnerPreset: () => ({
      id: 'generic',
      label: 'Generic',
      timing: {
        cyclesPerHertz: 14,
        hertzLabel: 'CPU'
      }
    }),
    isApple2UiEnabled: () => true,
    updateIoToggleUi: () => ioCalls.push('io'),
    scheduleReduxUxSync: (reason: string) => scheduleCalls.push(reason),
    litRender: () => {},
    html: (strings: TemplateStringsArray, ...values: unknown[]) => ({ strings, values })
  });
  return { controller, dom, state, runtime, scheduleCalls, ioCalls };
}

test('selectedClock returns null for none marker', () => {
  const { controller, dom } = createHarness();
  dom.clockSignal.value = '__none__';
  assert.equal(controller.selectedClock(), null);
  dom.clockSignal.value = 'clk';
  assert.equal(controller.selectedClock(), 'clk');
});

test('maskForWidth clamps to 64-bit and handles narrow widths', () => {
  const { controller } = createHarness();
  assert.equal(controller.maskForWidth(1), 1n);
  assert.equal(controller.maskForWidth(8), 255n);
  assert.equal(controller.maskForWidth(80), (1n << 64n) - 1n);
});

test('refreshStatus without simulator writes not-initialized labels', () => {
  const { controller, dom, scheduleCalls } = createHarness();
  controller.refreshStatus();
  assert.equal(dom.simStatus.textContent, 'Simulator not initialized');
  assert.equal(dom.traceStatus.textContent, 'Trace disabled');
  assert.match(dom.backendStatus.textContent, /Backend: compiler/);
  assert.equal(scheduleCalls.includes('refreshStatus:no-sim'), true);
});

test('repeated status updates preserve unchanged labels but repair stale text', () => {
  const { controller, dom } = createHarness();
  controller.refreshStatus();
  const writes: string[] = [];
  const original = dom.backendStatus;
  dom.backendStatus = new Proxy(original, {
    set(target, key, value) {
      writes.push(value);
      return Reflect.set(target, key, value);
    }
  });
  controller.refreshStatus();
  assert.deepEqual(writes, []);
  original.textContent = 'stale';
  controller.refreshStatus();
  assert.equal(writes.length, 1);
  assert.match(dom.backendStatus.textContent, /Backend: compiler/);
});

test('refreshStatus with simulator writes running metrics and queues sync', () => {
  const { controller, dom, runtime, scheduleCalls, ioCalls } = createHarness();
  dom.clockSignal.value = 'clk';
  runtime.sim = {
    signal_count: () => 7,
    reg_count: () => 3,
    clock_mode: () => 'forced',
    trace_enabled: () => true,
    trace_change_count: () => 99,
    runner_kind: () => 'apple2',
    features: {
      hasSignalIndex: false,
      hasLiveTrace: false
    }
  };
  controller.refreshStatus();
  assert.match(dom.simStatus.textContent, /Cycle 123 \| 7 signals \| 3 regs/);
  assert.match(dom.simStatus.textContent, /14,000 cyc\/s/);
  assert.match(dom.simStatus.textContent, /1,000 CPU Hz/);
  assert.match(dom.traceStatus.textContent, /Trace enabled \| changes 99/);
  assert.match(dom.backendStatus.textContent, /name-mode/);
  assert.match(dom.backendStatus.textContent, /vcd-snapshot/);
  assert.match(dom.runnerStatus.textContent, /Generic \| apple2 mode/);
  assert.match(dom.apple2KeyStatus.textContent, /Keyboard queue: 2/);
  assert.equal(ioCalls.length, 1);
  assert.equal(scheduleCalls.includes('refreshStatus'), true);
});
