import test from 'node:test';
import assert from 'node:assert/strict';

import {
  scheduleRunFrame,
  normalizeApple2KeyCode,
  normalizeUartKeyCode,
  parseStepTickCount,
  parseRunLoopConfig,
  executeGenericRunBatch,
  shouldRefreshUiAfterRun
} from '../../../../app/components/sim/services/loop_runtime_service';

test('normalizeApple2KeyCode normalizes lowercase and control keys', () => {
  assert.equal(normalizeApple2KeyCode('a'), 65);
  assert.equal(normalizeApple2KeyCode('\n'), 13);
  assert.equal(normalizeApple2KeyCode(String.fromCharCode(127)), 8);
  assert.equal(normalizeApple2KeyCode(null), null);
});

test('normalizeUartKeyCode preserves character case while normalizing controls', () => {
  assert.equal(normalizeUartKeyCode('a'), 97);
  assert.equal(normalizeUartKeyCode('A'), 65);
  assert.equal(normalizeUartKeyCode('\n'), 13);
  assert.equal(normalizeUartKeyCode(String.fromCharCode(127)), 8);
  assert.equal(normalizeUartKeyCode(null), null);
});

test('parseStepTickCount and parseRunLoopConfig clamp values', () => {
  assert.equal(parseStepTickCount('0'), 1);
  assert.equal(parseStepTickCount('12'), 12);
  assert.deepEqual(parseRunLoopConfig({ runBatchRaw: '0', uiUpdateCyclesRaw: '' }), { batch: 1, uiEvery: 1 });
  assert.deepEqual(parseRunLoopConfig({ runBatchRaw: '10', uiUpdateCyclesRaw: '20' }), { batch: 10, uiEvery: 20 });
});

test('executeGenericRunBatch advances cycles and stops on breakpoint', () => {
  const state = { cycle: 0 };
  let tickCalls = 0;
  let breakChecks = 0;
  const result = executeGenericRunBatch({
    runtime: {
      sim: {
        run_ticks: () => {
          tickCalls += 1;
        },
        run_clock_ticks: () => {}
      }
    },
    state,
    batch: 5,
    selectedClock: () => null,
    setCycleState: (value: number) => {
      state.cycle = value;
    },
    checkBreakpoints: () => {
      breakChecks += 1;
      return breakChecks === 3 ? { signal: 'x', value: 1n } : null;
    }
  });

  assert.equal(tickCalls, 3);
  assert.equal(state.cycle, 3);
  assert.deepEqual(result.hit, { signal: 'x', value: 1n });
  assert.equal(result.cyclesRan, 3);
});

test('shouldRefreshUiAfterRun respects run state and tabs', () => {
  assert.equal(shouldRefreshUiAfterRun({
    state: { running: false, uiCyclesPending: 0, activeTab: 'vcdTab' },
    hit: null,
    uiEvery: 10,
    isComponentTabActive: () => false
  }), true);

  assert.equal(shouldRefreshUiAfterRun({
    state: { running: true, uiCyclesPending: 2, activeTab: 'vcdTab' },
    hit: null,
    uiEvery: 10,
    isComponentTabActive: () => false
  }), false);
});

test('shouldRefreshUiAfterRun suppresses follower refresh while running when trace is disabled', () => {
  assert.equal(shouldRefreshUiAfterRun({
    state: { running: true, uiCyclesPending: 200, activeTab: 'memoryTab' },
    hit: null,
    uiEvery: 10,
    isComponentTabActive: () => true,
    traceFollowEnabled: false
  }), false);

  assert.equal(shouldRefreshUiAfterRun({
    state: { running: false, uiCyclesPending: 200, activeTab: 'memoryTab' },
    hit: null,
    uiEvery: 10,
    isComponentTabActive: () => true,
    traceFollowEnabled: false
  }), true);
});

test('Game Boy schedules one visible task and drops callbacks from a previous run or board', () => {
  const tasks: Array<() => void> = [];
  const frames: Array<() => void> = [];
  const runtime = { gameboy: {} };
  let ticks = 0;
  const schedule = () => scheduleRunFrame(
    runtime, (cb: () => void) => frames.push(cb), () => ticks++, (cb: () => void) => tasks.push(cb)
  );
  schedule();
  schedule(); // A pause and resume can occur before the next callback.
  assert.equal(tasks.length, 2);
  tasks[0]();
  assert.equal(ticks, 0);
  tasks[1]();
  assert.equal(ticks, 1);
  schedule();
  runtime.gameboy = {};
  tasks[2]();
  assert.equal(ticks, 1);
  assert.equal(frames.length, 0);
});

test('Game Boy clocks can overlap a paint without overwriting an unseen LCD frame', () => {
  const tasks: Array<() => void> = [];
  const frames: Array<() => void> = [];
  const runtime = { gameboy: {} };
  const events: string[] = [];
  const present = () => scheduleRunFrame(runtime, cb => frames.push(cb),
    () => events.push('clock'), cb => tasks.push(cb), () => events.push('paint'));
  present();
  assert.deepEqual(events, ['paint']);
  tasks.shift()!();
  // Hardware finishes another frame before the first animation callback.
  present();
  assert.deepEqual(events, ['paint', 'clock']);
  assert.equal(tasks.length, 0);
  for (const frame of frames.splice(0)) frame();
  tasks.shift()!();
  assert.deepEqual(events, ['paint', 'clock', 'paint']);
  tasks.shift()!();
  for (const frame of frames.splice(0)) frame();
  // A slower board that already had a paint opportunity doesn't wait.
  present();
  assert.deepEqual(events, ['paint', 'clock', 'paint', 'clock', 'paint']);
});

test('Changing Game Boy boards cancels deferred LCD work as well as outstanding clocks', () => {
  const tasks: Array<() => void> = [];
  const frames: Array<() => void> = [];
  const runtime = { gameboy: {} };
  let count = 0;
  const present = () => scheduleRunFrame(runtime, cb => frames.push(cb), () => {},
    cb => tasks.push(cb), () => count++);
  present();
  tasks.shift()!();
  present();
  runtime.gameboy = {};
  for (const frame of frames.splice(0)) frame();
  while (tasks.length) tasks.shift()!();
  assert.equal(count, 1);
});

test('the Game Boy worker receives the browser presentation timestamp despite a late callback', () => {
  const frames: Array<(timestamp: number) => void> = [];
  const schedule = (callback: (timestamp: number) => void) => frames.push(callback);
  let seen: number | undefined;
  scheduleRunFrame({ gameboy: {} }, schedule, timestamp => { seen = timestamp; }, schedule);
  frames[0](16.667);
  assert.equal(seen, 16.667);
});
