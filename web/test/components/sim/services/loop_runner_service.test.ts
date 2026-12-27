import test from 'node:test';
import assert from 'node:assert/strict';

import { createSimLoopRunnerService } from '../../../../app/components/sim/services/loop_runner_service';

function createHarness({
  runBatch = '10',
  uiUpdateCycles = '10',
  nowSequence = null,
  stopAt = null,
  traceEnabled = false
}: {
  runBatch?: string | number;
  uiUpdateCycles?: string | number;
  nowSequence?: number[] | null;
  stopAt?: number | null;
  traceEnabled?: boolean;
} = {}) {
  const calls: string[] = [];
  const runCalls: number[] = [];
  const dom = {
    stepTicks: { value: '1' },
    runBatch: { value: String(runBatch) },
    uiUpdateCycles: { value: String(uiUpdateCycles) }
  };
  const state = {
    running: true,
    cycle: 0,
    uiCyclesPending: 0,
    activeTab: 'ioTab',
    breakpoints: stopAt != null ? [{ name: 'debug_pc', value: 0x100n }] : [],
    apple2: {
      keyQueue: [],
      lastCpuResult: null,
      lastSpeakerToggles: 0,
      ioConfig: {}
    }
  };
  const runtime = {
    sim: {
      runner_run_cycles: (cycles: number) => {
        runCalls.push(cycles);
        return {
          key_cleared: false,
          speaker_toggles: 0,
          cycles_run: cycles
        };
      },
      trace_enabled: () => traceEnabled,
      trace_capture: () => {}
    },
    throughput: {
      cyclesPerSecond: 0,
      lastSampleTimeMs: null,
      lastSampleCycle: 0
    }
  };

  const nowValues = Array.isArray(nowSequence) ? nowSequence.slice() : null;
  const nowMs = () => {
    if (!nowValues || nowValues.length === 0) {
      return Date.now();
    }
    if (nowValues.length === 1) {
      return nowValues[0];
    }
    return nowValues.shift();
  };

  const controller = createSimLoopRunnerService({
    dom,
    state,
    runtime,
    isApple2UiEnabled: () => true,
    refreshStatus: () => calls.push('refreshStatus'),
    updateApple2SpeakerAudio: () => calls.push('updateApple2SpeakerAudio'),
    setCycleState: (v: number) => {
      state.cycle = v;
      calls.push(`setCycle:${v}`);
    },
    setUiCyclesPendingState: (v: number) => {
      state.uiCyclesPending = v;
      calls.push(`setPending:${v}`);
    },
    setRunningState: (v: boolean) => {
      state.running = v;
      calls.push(`setRunning:${v}`);
    },
    selectedClock: () => null,
    checkBreakpoints: () => stopAt === state.cycle ? { signal: 'debug_pc', value: 0x100n } : null,
    formatValue: (value: unknown) => String(value),
    log: (message: unknown) => calls.push(`log:${message}`),
    drainTrace: () => calls.push('drainTrace'),
    refreshWatchTable: () => calls.push('refreshWatchTable'),
    refreshApple2Screen: () => calls.push('refreshApple2Screen'),
    refreshApple2Debug: () => calls.push('refreshApple2Debug'),
    refreshMemoryView: () => calls.push('refreshMemoryView'),
    isComponentTabActive: () => state.activeTab === 'componentGraphTab',
    refreshActiveComponentTab: () => calls.push('refreshActiveComponentTab'),
    requestFrame: () => calls.push('requestFrame'),
    nowMs
  });

  return { controller, dom, state, runtime, calls, runCalls };
}

test('runFrame skips follower refresh work while trace is disabled', () => {
  const { controller, state, calls, runCalls } = createHarness({
    runBatch: '7',
    uiUpdateCycles: '14'
  });

  controller.runFrame();
  assert.deepEqual(runCalls, [7]);
  assert.equal(state.cycle, 7);
  assert.equal(state.uiCyclesPending, 7);
  assert.equal(calls.includes('refreshWatchTable'), false);
  assert.equal(calls.includes('refreshApple2Screen'), false);

  controller.runFrame();
  assert.deepEqual(runCalls, [7, 7]);
  assert.equal(state.cycle, 14);
  assert.equal(state.uiCyclesPending, 14);
  assert.equal(calls.includes('drainTrace'), false);
  assert.equal(calls.includes('refreshWatchTable'), false);
  assert.equal(calls.includes('refreshApple2Screen'), false);
  assert.equal(calls.includes('refreshApple2Debug'), false);
});

test('runFrame refreshes follower views when trace is enabled', () => {
  const { controller, state, calls, runCalls } = createHarness({
    runBatch: '7',
    uiUpdateCycles: '14',
    traceEnabled: true
  });

  controller.runFrame();
  controller.runFrame();

  assert.deepEqual(runCalls, [7, 7]);
  assert.equal(state.cycle, 14);
  assert.equal(state.uiCyclesPending, 0);
  assert.equal(calls.includes('drainTrace'), true);
  assert.equal(calls.includes('refreshWatchTable'), true);
  assert.equal(calls.includes('refreshApple2Screen'), true);
  assert.equal(calls.includes('refreshApple2Debug'), true);
});

test('runFrame re-reads cycles/frame from DOM each frame', () => {
  const { controller, dom, runCalls } = createHarness({
    runBatch: '5',
    uiUpdateCycles: '1000'
  });

  controller.runFrame();
  dom.runBatch.value = '9';
  controller.runFrame();

  assert.deepEqual(runCalls, [5, 9]);
});

test('runFrame updates cycles-per-second sampling', () => {
  const { controller, runtime } = createHarness({
    runBatch: '20',
    uiUpdateCycles: '1000',
    nowSequence: [0, 100]
  });

  controller.resetThroughputSampling();
  controller.runFrame();

  assert.equal(Math.round(runtime.throughput.cyclesPerSecond), 200);
});

test('long runner steps yield between batches and stop if the simulator is replaced', async () => {
  const { controller, dom, runtime, runCalls } = createHarness();
  dom.stepTicks.value = '3000000';
  const task = controller.stepSimulation();
  assert.ok(runCalls.length > 0 && runCalls[0] < 3000000);
  const count = runCalls.length;
  runtime.sim = { ...runtime.sim };
  await task;
  assert.equal(runCalls.length, count);
});

test('runner steps commit the requested tick count exactly once', async () => {
  const { controller, dom, state, runCalls, calls } = createHarness();
  dom.stepTicks.value = '20001';
  await controller.stepSimulation();
  assert.equal(runCalls.reduce((sum, n) => sum + n, 0), 20001);
  assert.equal(state.cycle, 20001);
  assert.equal(calls.filter(name => name === 'refreshStatus').length, 1);
});

test('Game Boy limits long calls, clocks the joypad and refreshes I/O without tracing', () => {
  const { runtime, controller, runCalls, calls, state } = createHarness({
    runBatch: 20000,
    uiUpdateCycles: 128,
    traceEnabled: false,
    nowSequence: [0, 24, 25]
  });
  const advanced: number[] = [];
  const gameboy = { slice: 128, pad: { advance: (dots: number) => advanced.push(dots) } };
  Object.assign(runtime, { gameboy });
  controller.runFrame();
  assert.deepEqual(runCalls, [128]);
  assert.equal(state.cycle, 128);
  assert.equal(gameboy.slice, 64);
  assert.deepEqual(advanced, runCalls);
  assert.ok(calls.includes('refreshApple2Screen'));
  assert.ok(calls.includes('requestFrame'));
});

test('Game Boy batches status updates independently of the next clock slice', () => {
  const { controller, runtime, calls, runCalls } = createHarness({
    runBatch: 2048, uiUpdateCycles: 20000, nowSequence: [10, 20, 20, 30, 40, 40]
  });
  Object.assign(runtime, { gameboy: { slice: 128, pad: { advance: () => {} } } });
  controller.runFrame();
  controller.runFrame();
  assert.equal(runCalls.length, 2);
  assert.equal(calls.filter(call => call === 'refreshStatus').length, 1);
});

test('Game Boy observes breakpoints inside a clock batch and stops on the matching dot', () => {
  const { controller, runtime, calls, runCalls, state } = createHarness({ stopAt: 3 });
  Object.assign(runtime, { gameboy: { slice: 128, pad: { advance: () => {} } } });
  controller.runFrame();
  assert.equal(state.cycle, 3);
  assert.equal(state.running, false);
  assert.deepEqual(runCalls, [1, 1, 1]);
  assert.equal(calls.includes('requestFrame'), false);
  assert.ok(calls.some(call => call.includes('Breakpoint hit at cycle 3: debug_pc=')));
});

test('a live Game Boy step pauses before yielding and ignores the old clock callback', async () => {
  const { controller, dom, runtime, state } = createHarness();
  Object.assign(runtime, { gameboy: { slice: 128, pad: { advance: () => {} } } });
  dom.stepTicks.value = '1024';
  const stepping = controller.stepSimulation();
  controller.runFrame();
  await stepping;
  assert.equal(state.cycle, 1024);
  assert.equal(state.running, false);
});

test('a restart at the same dot cancels any step in progress and can resume the board', async () => {
  const { controller, dom, runtime, state } = createHarness();
  const gameboy = { generation: 2, slice: 128, pad: { advance: () => {} } };
  Object.assign(runtime, { gameboy });
  const runBtn = { disabled: false };
  Object.assign(dom, { runBtn });
  state.running = false;
  dom.stepTicks.value = '1024';
  const stepping = controller.stepSimulation();
  gameboy.generation++;
  assert.equal(runBtn.disabled, false);
  await stepping;
  assert.equal(state.cycle, 512);
});

test('Game Boy presents every completed LCD frame even between debugger refreshes', () => {
  const { controller, runtime, state, calls } = createHarness({
    runBatch: 20000,
    uiUpdateCycles: 1000000,
    nowSequence: [1, 5, 5, 6, 8, 8]
  });
  const stops: boolean[] = [];
  let dots = 0;
  Object.assign(runtime, { gameboy: { slice: 8192, pad: { advance: (n: number) => { dots += n; } } } });
  Object.assign(runtime.sim, {
    runner_run_cycles(_n: number, _key: number, _ready: boolean, stopAtFrame: boolean) {
      stops.push(stopAtFrame);
      return { cycles_run: stops.length === 1 ? 8192 : 37, frames_completed: stops.length - 1 };
    }
  });
  controller.runFrame();
  controller.runFrame();
  assert.deepEqual(stops, [true, true]);
  assert.equal(dots, 8229);
  assert.equal(Reflect.get(runtime, 'gameboy').slice, 16384, 'A short VBlank remainder must not reduce the next batch');
  assert.equal(state.uiCyclesPending, 8229);
  assert.equal(calls.filter(call => call === 'refreshStatus').length, 2);
  assert(!calls.includes('refreshWatchTable'));
});

test('a Game Boy worker packet samples each debugger boundary but presents only the final status', () => {
  const { controller, runtime, state, calls } = createHarness({ runBatch: 20000, uiUpdateCycles: 20000 });
  const inputs: number[] = [];
  Object.assign(runtime, { gameboy: {
    pad: { advance: (_dots: number, mask: number) => inputs.push(mask) },
    runWorker(_batch: number, _now: number, consume: (sample: object) => void) {
      for (const dots of [20000, 20000, 20000, 10224]) {
        consume({ joystick: dots === 10224 ? 255 : 254, result: {
          cycles_run: dots, frames_completed: dots === 10224 ? 1 : 0
        } });
      }
      return true;
    }
  } });
  controller.runFrame();
  assert.equal(state.cycle, 70224);
  assert.equal(state.uiCyclesPending, 10224);
  assert.deepEqual(inputs, [1, 1, 1, 0]);
  assert.equal(calls.filter(name => name === 'refreshWatchTable').length, 3);
  assert.equal(calls.filter(name => name === 'drainTrace').length, 3);
  assert.equal(calls.filter(name => name === 'refreshApple2Debug').length, 1);
  assert.equal(calls.filter(name => name === 'refreshStatus').length, 1);
  assert.equal(calls.filter(name => name === 'requestFrame').length, 1);
});

test('a traced Game Boy packet updates the visible schematic once while keeping all clock samples', () => {
  const { controller, state, runtime, calls } = createHarness({ traceEnabled: true });
  state.activeTab = 'componentGraphTab';
  Object.assign(runtime, { gameboy: {
    pad: { advance() {} },
    runWorker(_batch: number, _now: number, consume: (sample: object) => void) {
      for (let i = 0; i < 4; i++) {
        consume({ joystick: 255, result: { cycles_run: 32, frames_completed: 0 } });
      }
      return true;
    }
  } });
  controller.runFrame();
  assert.equal(state.cycle, 128);
  assert.equal(calls.filter(name => name === 'drainTrace').length, 4);
  assert.equal(calls.filter(name => name === 'refreshWatchTable').length, 4);
  assert.equal(calls.filter(name => name === 'refreshActiveComponentTab').length, 1);
  assert.ok(calls.indexOf('refreshActiveComponentTab') > calls.lastIndexOf('drainTrace'));
});

test('worker batches continue without presentation callbacks and stop exactly at a breakpoint', async () => {
  const { controller, state, runtime, calls } = createHarness({ stopAt: 23 });
  let batches = 0;
  Object.assign(runtime.sim, {
    async advance({ count }: { count: number }) {
      assert.equal(count, 10);
      if (++batches > 3) throw new Error('Clock restarted');
      const hit = batches === 3 ? { signal: 'debug_pc', value: 0x100n } : undefined;
      return { cycles_run: hit ? 3 : 10, hit, speaker_toggles: 0 };
    }
  });
  controller.runFrame();
  controller.runFrame();
  await new Promise<void>(done => setTimeout(done, 0));
  assert.equal(state.cycle, 23);
  assert.equal(state.running, false);
  assert.equal(batches, 3);
  assert.equal(calls.filter(call => call === 'requestFrame').length, 1);
  assert.equal(calls.filter(call => call === 'refreshApple2Screen').length, 1);
  assert.ok(calls.some(call => call.startsWith('log:Breakpoint hit at cycle 23:')));
});

test('a failed Game Boy debugger finishes the remaining step once on the local state', async () => {
  const { controller, dom, runtime, state, runCalls } = createHarness();
  state.running = false;
  dom.stepTicks.value = '5601';
  let attempts = 0;
  const debug = async () => {
    attempts++;
    if (attempts === 1) return { cycles_run: 4096, speaker_toggles: 0, joystick: 255 };
    board.usingFallback = true;
    board.canDebug = false;
  };
  const board = {
    generation: 1, canDebug: true, usingFallback: false, advance: debug,
    stopPlayback() {}, pad: { advance() {} }
  };
  Object.assign(runtime, { gameboy: board });
  await controller.stepSimulation();
  assert.equal(state.cycle, 5601);
  assert.deepEqual(runCalls, [512, 512, 481]);
  assert.equal(attempts, 2);
});
