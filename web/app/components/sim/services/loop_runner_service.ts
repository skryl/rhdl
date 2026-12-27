import { writeMappedKey } from './machine_io';
import type { GameBoySession } from '../../gameboy/lib/session';
import type { WorkerSimulator } from '../runtime/worker_simulator';
import type { ClockSample } from '../../gameboy/lib/clock';
import { gameBoySlice } from '../../gameboy/lib/controls';
import {
  scheduleRunFrame,
  normalizeApple2KeyCode,
  normalizeUartKeyCode,
  normalizeMappedKeyCode,
  parseStepTickCount,
  parseRunLoopConfig,
  executeGenericRunBatch,
  shouldRefreshUiAfterRun
} from './loop_runtime_service';

function requireFn(name: Unsafe, fn: Unsafe) {
  if (typeof fn !== 'function') {
    throw new Error(`createSimLoopRunnerService requires function: ${name}`);
  }
}

export function createSimLoopRunnerService({
  dom,
  state,
  runtime,
  isApple2UiEnabled,
  refreshStatus,
  updateApple2SpeakerAudio,
  setCycleState,
  setUiCyclesPendingState,
  setRunningState,
  selectedClock,
  checkBreakpoints,
  formatValue,
  log,
  drainTrace,
  refreshWatchTable,
  refreshApple2Screen,
  refreshApple2Debug,
  refreshMemoryView,
  isComponentTabActive,
  refreshActiveComponentTab,
  requestFrame = globalThis.requestAnimationFrame,
  nowMs = () => (globalThis.performance && typeof globalThis.performance.now === 'function'
    ? globalThis.performance.now()
    : Date.now())
}: Unsafe = {}) {
  if (!dom || !state || !runtime) {
    throw new Error('createSimLoopRunnerService requires dom/state/runtime');
  }
  requireFn('isApple2UiEnabled', isApple2UiEnabled);
  requireFn('refreshStatus', refreshStatus);
  requireFn('updateApple2SpeakerAudio', updateApple2SpeakerAudio);
  requireFn('setCycleState', setCycleState);
  requireFn('setUiCyclesPendingState', setUiCyclesPendingState);
  requireFn('setRunningState', setRunningState);
  requireFn('selectedClock', selectedClock);
  requireFn('checkBreakpoints', checkBreakpoints);
  requireFn('formatValue', formatValue);
  requireFn('log', log);
  requireFn('drainTrace', drainTrace);
  requireFn('refreshWatchTable', refreshWatchTable);
  requireFn('refreshApple2Screen', refreshApple2Screen);
  requireFn('refreshApple2Debug', refreshApple2Debug);
  requireFn('refreshMemoryView', refreshMemoryView);
  requireFn('isComponentTabActive', isComponentTabActive);
  requireFn('refreshActiveComponentTab', refreshActiveComponentTab);
  requireFn('requestFrame', requestFrame);
  requireFn('nowMs', nowMs);

  let lastStatus = -Infinity;

  function resetThroughputSampling() {
    lastStatus = -Infinity;
    if (!runtime.throughput || typeof runtime.throughput !== 'object') {
      runtime.throughput = {};
    }
    runtime.throughput.cyclesPerSecond = 0;
    runtime.throughput.lastSampleTimeMs = nowMs();
    runtime.throughput.lastSampleCycle = state.cycle;
  }

  function updateThroughputSampling() {
    if (!runtime.throughput || typeof runtime.throughput !== 'object') {
      runtime.throughput = {};
    }
    const sampleTime = nowMs();
    const prevTime = Number(runtime.throughput.lastSampleTimeMs);
    const prevCycle = Number(runtime.throughput.lastSampleCycle);
    const cycleNow = Number(state.cycle) || 0;

    if (!Number.isFinite(prevTime) || !Number.isFinite(prevCycle) || cycleNow < prevCycle) {
      runtime.throughput.lastSampleTimeMs = sampleTime;
      runtime.throughput.lastSampleCycle = cycleNow;
      return;
    }

    const elapsedMs = sampleTime - prevTime;
    if (!Number.isFinite(elapsedMs) || elapsedMs < 50) {
      return;
    }

    const deltaCycles = Math.max(0, cycleNow - prevCycle);
    const instantaneous = elapsedMs > 0 ? (deltaCycles * 1000) / elapsedMs : 0;
    const previous = Number(runtime.throughput.cyclesPerSecond);
    runtime.throughput.cyclesPerSecond = Number.isFinite(previous) && previous > 0
      ? (previous * 0.7) + (instantaneous * 0.3)
      : instantaneous;
    runtime.throughput.lastSampleTimeMs = sampleTime;
    runtime.throughput.lastSampleCycle = cycleNow;
  }

  function currentIoConfig() {
    return state.apple2?.ioConfig || {};
  }

  function readMappedSoundByte() {
    const soundCfg = currentIoConfig().sound || {};
    if (!soundCfg.enabled || soundCfg.mode !== 'memory_mapped') {
      return null;
    }
    const addr = Number.parseInt(soundCfg.addr, 10);
    if (!Number.isFinite(addr) || addr < 0) {
      return null;
    }
    if (runtime.sim.mappedSound) return runtime.sim.mappedSound();
    if (typeof runtime.sim.memory_read_byte !== 'function') {
      return null;
    }
    return runtime.sim.memory_read_byte(addr & 0xFFFF, { mapped: true }) & 0xFF;
  }

  function pollMappedSound(cyclesRun: Unsafe) {
    const soundCfg = currentIoConfig().sound || {};
    if (!soundCfg.enabled || soundCfg.mode !== 'memory_mapped') {
      state.apple2.lastMappedSoundValue = null;
      return;
    }
    const current = readMappedSoundByte();
    if (current == null) {
      return;
    }

    const mask = Number.parseInt(soundCfg.mask, 10);
    const bitMask = Number.isFinite(mask) ? (mask & 0xFF) : 0x01;
    const previous = Number.parseInt(state.apple2.lastMappedSoundValue, 10);
    state.apple2.lastMappedSoundValue = current;
    if (!Number.isFinite(previous)) {
      return;
    }

    const toggledBits = (previous ^ current) & bitMask;
    if (!toggledBits) {
      return;
    }
    const toggles = toggledBits.toString(2).split('1').length - 1;
    state.apple2.lastSpeakerToggles = (state.apple2.lastSpeakerToggles || 0) + toggles;
    updateApple2SpeakerAudio(toggles, Math.max(1, cyclesRun));
  }

  function runGenericCycles(cycles: Unsafe) {
    const ticks = Math.max(0, Number.parseInt(cycles, 10) || 0);
    const clk = selectedClock();
    if (clk) {
      runtime.sim.run_clock_ticks(clk, ticks);
    } else {
      runtime.sim.run_ticks(ticks);
    }
    state.cycle += ticks;
    pollMappedSound(ticks);
    if (runtime.sim.trace_enabled()) {
      runtime.sim.trace_capture();
    }
  }

  function queueApple2Key(value: Unsafe) {
    if (!isApple2UiEnabled()) {
      return;
    }

    const ioConfig = currentIoConfig();
    const keyboardCfg = ioConfig.keyboard || {};
    if (keyboardCfg.enabled === false) {
      return;
    }
    const normalized = keyboardCfg.mode === 'memory_mapped'
      ? normalizeMappedKeyCode(value, keyboardCfg)
      : (keyboardCfg.mode === 'uart'
          ? normalizeUartKeyCode(value)
          : normalizeApple2KeyCode(value));
    if (normalized == null) {
      return;
    }

    if (runtime.sim?.queueInput && (keyboardCfg.mode === 'uart' || keyboardCfg.mode === 'memory_mapped')) {
      runtime.sim.queueInput(normalized);
      refreshStatus();
      return;
    }
    if (keyboardCfg.mode === 'uart' && typeof runtime.sim?.runner_riscv_uart_receive_bytes === 'function') {
      runtime.sim.runner_riscv_uart_receive_bytes(new Uint8Array([normalized & 0xFF]));
      refreshStatus();
      return;
    }

    if (keyboardCfg.mode === 'memory_mapped' && typeof runtime.sim?.memory_write_byte === 'function') {
      writeMappedKey((addr, value) => runtime.sim.memory_write_byte(addr, value, { mapped: true }),
        keyboardCfg, normalized);
      refreshStatus();
      return;
    }

    state.apple2.keyQueue.push(normalized);
    refreshStatus();
  }

  function runApple2Cycles(cycles: Unsafe, captureTrace = true, stopAtFrame = false) {
    if (!runtime.sim || !isApple2UiEnabled()) {
      return;
    }

    if (typeof runtime.sim.runner_run_cycles !== 'function') {
      runGenericCycles(cycles);
      return;
    }

    const key = state.apple2.keyQueue[0];
    const keyReady = state.apple2.keyQueue.length > 0;
    const requestedCycles = Math.max(0, Number.parseInt(cycles, 10) || 0);
    const result = stopAtFrame
      ? runtime.sim.runner_run_cycles(cycles, key || 0, keyReady, true)
      : runtime.sim.runner_run_cycles(cycles, key || 0, keyReady);
    if (!result) {
      runGenericCycles(cycles);
      return;
    }

    if (result.key_cleared && state.apple2.keyQueue.length > 0) {
      state.apple2.keyQueue.shift();
    }

    const cyclesRun = Math.max(0, Number.parseInt(result.cycles_run, 10) || 0);
    if (requestedCycles > 0 && cyclesRun === 0) {
      // Some runner backends can report zero cycles even when work was requested.
      // Fall back to generic clocked stepping so run/step still progresses.
      if (keyReady && state.apple2.keyQueue.length > 0) {
        state.apple2.keyQueue.shift();
      }
      runGenericCycles(cycles);
      return;
    }

    return acceptRunnerResult(result, cyclesRun, captureTrace, stopAtFrame);
  }

  function acceptRunnerResult(result: Unsafe, cyclesRun: number, captureTrace: boolean,
                              stopAtFrame: boolean, sampledButtons?: number) {
    const speakerToggles = Math.max(0, Number.parseInt(result.speaker_toggles, 10) || 0);
    state.apple2.lastCpuResult = result;
    state.apple2.lastSpeakerToggles = speakerToggles;
    state.cycle += cyclesRun;
    runtime.gameboy?.pad.advance(cyclesRun, sampledButtons);
    if (speakerToggles > 0) {
      updateApple2SpeakerAudio(speakerToggles, Math.max(1, cyclesRun));
    }
    pollMappedSound(cyclesRun);
    if (captureTrace && runtime.sim.trace_enabled()) {
      runtime.sim.trace_capture();
    }
    return stopAtFrame && result.frames_completed > 0;
  }

  function isTraceFollowEnabled() {
    if (!runtime.sim || typeof runtime.sim.trace_enabled !== 'function') {
      return false;
    }
    return runtime.sim.trace_enabled() === true;
  }

  type WorkerClock = WorkerSimulator | GameBoySession;
  let stepping = false;
  let runningWorker: { clock: WorkerClock; pending: Promise<unknown> } | undefined;
  let paintPending: WorkerClock | undefined;

  function isCurrent(clock: WorkerClock) {
    return clock === runtime.sim || clock === runtime.gameboy;
  }

  async function advanceWorker(clock: WorkerClock, count: number, continuous: boolean) {
    const generation = clock.generation;
    const queue = state.apple2.keyQueue;
    const result = await clock.advance({
      count, clock: selectedClock(), key: queue[0], interactive: continuous,
      breakpoints: continuous ? state.breakpoints : undefined
    });
    if (!isCurrent(clock) || clock.generation !== generation || !result) return;
    if (result.key_cleared && queue.length) queue.shift();
    const sampled = 'joystick' in result ? Number(result.joystick) ^ 255 : undefined;
    acceptRunnerResult(result, result.cycles_run, false, false, sampled);
    return result;
  }

  // The worker clock is independent of the display refresh rate. A slow
  // paint can coalesce screen updates, never clock edges or trace data.
  function requestWorkerPaint(clock: WorkerClock, uiEvery: number) {
    if (paintPending === clock) return;
    paintPending = clock;
    requestFrame(() => {
      if (paintPending !== clock) return;
      paintPending = undefined;
      if (!isCurrent(clock) || !state.running) return;
      if (finishBatch(null, 0, uiEvery, false, true)) {
        lastStatus = nowMs();
        refreshStatus();
      }
    });
  }

  async function runWorkerFrame(clock: WorkerClock, batch: number, uiEvery: number) {
    // Pause followed immediately by Run must not create two clock loops.
    if (runningWorker?.clock === clock) return;
    if (globalThis.document?.hidden) {
      scheduleRunFrame(runtime, requestFrame, runFrame);
      return;
    }
    const pending = advanceWorker(clock, batch, true);
    runningWorker = { clock, pending };
    try {
      const result = await pending;
      if (!isCurrent(clock)) return;
      if (!result) {
        if (state.running) scheduleRunFrame(runtime, requestFrame, runFrame);
        return;
      }
      const hit = result.hit;
      if (hit) {
        setRunningState(false);
        log(`Breakpoint hit at cycle ${state.cycle}: ${hit.signal}=${formatValue(hit.value, 64)}`);
      }
      if (!state.running) {
        finishBatch(hit, result.cycles_run, uiEvery, false, false);
        return;
      }
      setUiCyclesPendingState(state.uiCyclesPending + result.cycles_run);
      requestWorkerPaint(clock, uiEvery);
    } catch (err) {
      if (!isCurrent(clock)) return;
      setRunningState(false);
      log('Run error: ' + (err instanceof Error ? err.message : String(err)));
      refreshStatus();
    } finally {
      if (runningWorker?.pending === pending) runningWorker = undefined;
    }
    if (state.running && isCurrent(clock)) runFrame();
  }

  async function stepSimulation() {
    const sim = runtime.sim;
    if (!sim || stepping) {
      return;
    }

    const ticks = parseStepTickCount(dom.stepTicks?.value);
    const board = runtime.gameboy;
    const generation = board?.generation;
    if (board?.canDebug && !state.running) board.stopPlayback();
    else board?.stopClock?.();
    if ((board || sim.advance) && state.running) {
      setRunningState(false);
      refreshStatus();
    }

    // Large hardware boots can take minutes. Yield between WASM calls so the
    // page can repaint and the user can reset or switch designs.
    const controls = (board ? [dom.stepBtn] : [dom.stepBtn, dom.runBtn])
      .filter(control => control && !control.disabled);
    stepping = true;
    let remaining = ticks;
    try {
      const worker: WorkerClock | undefined = board?.canDebug ? board : (sim.advance ? sim : undefined);
      if (worker) {
        for (const control of controls) control.disabled = true;
        const epoch = worker.generation;
        // A batch queued before Pause may have consumed the pending key.
        if (runningWorker?.clock === worker) await runningWorker.pending;
        if (!isCurrent(worker) || worker.generation !== epoch || state.running) return;
        while (remaining > 0) {
          const result = await advanceWorker(worker, Math.min(4096, remaining), false);
          if (!isCurrent(worker) || worker.generation !== epoch || state.running) return;
          if (!result) {
            if (board?.usingFallback) break;
            return;
          }
          remaining -= result.cycles_run;
        }
      }

      // Supported workers normally consume the full request above. A
      // Game Boy worker failure leaves a complete local checkpoint, so
      // only the uncommitted dots need to run on the fallback path.
      if (remaining > 0 && isApple2UiEnabled()) {
        const batch = board ? 512 : 4096;
        if (remaining > batch) {
          for (const control of controls) control.disabled = true;
        }
        while (remaining > 0) {
          const count = Math.min(remaining, batch);
          runApple2Cycles(count, remaining === count);
          remaining -= count;
          if (!remaining) break;
          const cycle = state.cycle;
          await new Promise<void>(resolve => setTimeout(resolve, 0));
          if (runtime.sim !== sim || state.cycle !== cycle) return;
          if (board && (runtime.gameboy !== board || board.generation !== generation || state.running)) return;
        }
      } else if (remaining > 0) {
        const clk = selectedClock();
        if (clk) sim.run_clock_ticks(clk, remaining);
        else sim.run_ticks(remaining);
        setCycleState(state.cycle + remaining);
      }
    } catch (err) {
      if (runtime.sim !== sim) return;
      log(`Step error: ${err instanceof Error ? err.message : String(err)}`);
      setRunningState(false);
    } finally {
      stepping = false;
      for (const control of controls) control.disabled = false;
    }

    drainTrace();
    refreshWatchTable();
    refreshApple2Screen();
    refreshApple2Debug();
    refreshMemoryView();
    if (isComponentTabActive()) {
      refreshActiveComponentTab();
    }
    setUiCyclesPendingState(0);
    refreshStatus();
  }

  function runFrame(timestamp?: number) {
    if (!state.running || !runtime.sim) {
      if (!stepping) runtime.gameboy?.stopClock?.();
      refreshStatus();
      return;
    }

    const { batch, uiEvery } = parseRunLoopConfig({
      runBatchRaw: dom.runBatch?.value,
      uiUpdateCyclesRaw: dom.uiUpdateCycles?.value
    });
    if (runtime.sim.advance || (runtime.gameboy?.canDebug && state.breakpoints?.length)) {
      void runWorkerFrame(runtime.gameboy ?? runtime.sim, batch, uiEvery);
      return;
    }
    let hit = null;
    let cyclesRan = 0;
    let present = false;

    try {
      if (isApple2UiEnabled()) {
        const before = state.cycle;
        const board = runtime.gameboy;
        if (board && globalThis.document?.hidden) {
          board.stopClock?.();
          scheduleRunFrame(runtime, requestFrame, runFrame, requestFrame);
          return;
        }
        if (board?.runWorker && !state.breakpoints?.length) {
          let refresh = false;
          let panelsDirty = false;
          const markPanelsDirty = () => { panelsDirty = true; };
          // Pace against the display clock. A busy UI can invoke the
          // callback several milliseconds after this refresh started.
          const active = board.runWorker(batch, timestamp ?? nowMs(), (sample: ClockSample) => {
            const dots = sample.result.cycles_run;
            const frame = acceptRunnerResult(sample.result, dots, false, true, sample.joystick ^ 255);
            // Keep every requested watch and trace sample. The browser
            // can paint only the final panel state of this packet.
            if (finishBatch(null, dots, uiEvery, frame, true, markPanelsDirty)) refresh = true;
          });
          if (panelsDirty) refreshPanels();
          if (active) {
            if (refresh) {
              lastStatus = nowMs();
              refreshStatus();
            }
            scheduleRunFrame(runtime, requestFrame, runFrame, requestFrame);
            return;
          }
        } else {
          board?.stopClock?.();
        }
        const start = board ? nowMs() : 0;
        const count = board ? Math.min(board.slice, batch) : batch;
        if (board && state.breakpoints?.length) {
          // A batched call cannot expose an intermediate PC or input level.
          for (let dot = 0; dot < count; dot++) {
            present = !!runApple2Cycles(1, true, true);
            hit = checkBreakpoints();
            if (hit || present) break;
          }
        } else {
          present = !!runApple2Cycles(count, true, !!board);
        }
        cyclesRan = Math.max(0, state.cycle - before);
        if (board && !present) board.slice = gameBoySlice(cyclesRan, nowMs() - start, batch);
      } else {
        const genericRunResult = executeGenericRunBatch({
          runtime,
          state,
          batch,
          selectedClock,
          setCycleState,
          checkBreakpoints
        });
        cyclesRan = genericRunResult.cyclesRan;
        hit = genericRunResult.hit;
      }

      if (hit) {
        setRunningState(false);
        log(`Breakpoint hit at cycle ${state.cycle}: ${hit.signal}=${formatValue(hit.value, 64)}`);
      }
    } catch (err) {
      setRunningState(false);
      log(`Run error: ${err instanceof Error ? err.message : String(err)}`);
    }

    finishBatch(hit, cyclesRan, uiEvery, present, false);
  }

  function refreshPanels() {
    refreshApple2Screen();
    refreshApple2Debug();
    if (state.activeTab === 'memoryTab') refreshMemoryView();
    if (isComponentTabActive()) refreshActiveComponentTab();
  }

  function finishBatch(hit: Unsafe, cyclesRan: number, uiEvery: number, present: boolean,
                       deferStatus: boolean, updatePanels = refreshPanels) {
    setUiCyclesPendingState(Math.max(0, state.uiCyclesPending + cyclesRan));
    const traceFollowEnabled = isTraceFollowEnabled();
    const shouldRefreshUi = shouldRefreshUiAfterRun({
      state,
      hit,
      uiEvery,
      isComponentTabActive,
      traceFollowEnabled
    });

    const updateDebug = shouldRefreshUi || ((runtime.gameboy || runtime.sim?.advance) && state.uiCyclesPending >= uiEvery);
    if (updateDebug) {
      drainTrace();
      refreshWatchTable();
      updatePanels();
      setUiCyclesPendingState(0);
    }

    updateThroughputSampling();
    const now = nowMs();
    function updateStatus() {
      lastStatus = now;
      refreshStatus();
    }
    if (deferStatus) {
      return present || updateDebug || now - lastStatus >= 100;
    } else if (present && state.running) {
      scheduleRunFrame(runtime, requestFrame, runFrame, undefined, updateStatus);
    } else {
      if (!runtime.gameboy || updateDebug || now - lastStatus >= 100) updateStatus();
      if (state.running) scheduleRunFrame(runtime, requestFrame, runFrame);
    }
  }

  return {
    queueApple2Key,
    runApple2Cycles,
    stepSimulation,
    runFrame,
    resetThroughputSampling
  };
}
