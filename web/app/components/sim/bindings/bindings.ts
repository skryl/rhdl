import { invalidateWaveforms } from '../../watch/lib/waveform_updates';
import { startSimulation } from '../services/loop_runtime_service';
import type { GameBoyAction } from '../../gameboy/ui/panel';
import { createListenerGroup } from '../../../core/bindings/listener_group';

export function bindSimBindings({
  dom,
  state,
  runtime,
  sim,
  apple2,
  components,
  watch,
  store,
  log,
  scheduleAnimationFrame
}: Unsafe) {
  const listeners = createListenerGroup();
  const scheduleFrame = typeof scheduleAnimationFrame === 'function'
    ? scheduleAnimationFrame
    : ((cb: Unsafe) => requestAnimationFrame(cb));

  listeners.on(dom.initBtn, 'click', () => {
    sim.initializeSimulator();
  });

  function finishReset(traceEnabled: boolean) {
    sim.initializeTrace({ enabled: traceEnabled });
    watch.refreshTable();
    apple2.refreshScreen();
    apple2.refreshDebug();
    apple2.refreshMemoryView();
    if (components.isTabActive()) {
      components.refreshActiveTab();
    }
    apple2.updateSpeakerAudio(0, 0);
    sim.refreshStatus();
  }

  function restartGameBoy(action: GameBoyAction, run: boolean) {
    const board = runtime.gameboy;
    if (!board) return;
    try {
      const traceEnabled = runtime.sim.trace_enabled();
      if (action.kind === 'insert') board.insert(action.name, action.bytes);
      else if (action.kind === 'default') board.useDefault();
      else board.restart(action.kind === 'start' ? action.start : undefined);
      if (!run) store.setRunningState(false);
      store.setCycleState(board.startDots);
      store.setUiCyclesPendingState(0);
      sim.resetThroughputSampling?.();
      finishReset(traceEnabled);
      if (run && !state.running) dom.runBtn.click();
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      dom.gameboyPanel.showError(message);
      log(message);
    }
  }

  listeners.on(dom.gameboyPanel, 'gameboy-action', (event: Unsafe) => {
    if (!runtime.gameboy) return;
    const action: GameBoyAction = event.detail;
    if (action.kind === 'toggle') {
      (state.running ? dom.pauseBtn : dom.runBtn).click();
    } else {
      restartGameBoy(action, true);
    }
  });

  listeners.on(dom.resetBtn, 'click', () => {
    if (!runtime.sim) {
      return;
    }
    if (runtime.gameboy) {
      restartGameBoy({ kind: 'restart' }, false);
      return;
    }
    const traceEnabled = typeof runtime.sim.trace_enabled === 'function'
      ? runtime.sim.trace_enabled() === true
      : false;
    if (apple2.isUiEnabled()) {
      apple2.performResetSequence();
    } else {
      store.setRunningState(false);
      store.setCycleState(0);
      store.setUiCyclesPendingState(0);
      runtime.sim.reset();
    }
    finishReset(traceEnabled);
    log('Simulator reset');
  });

  listeners.on(dom.stepBtn, 'click', () => {
    sim.step();
  });

  listeners.on(dom.runBtn, 'click', () => {
    startSimulation({
      runtime, state,
      resetThroughputSampling: sim.resetThroughputSampling,
      setRunningState: store.setRunningState,
      refreshStatus: sim.refreshStatus,
      requestFrame: scheduleFrame,
      runFrame: sim.runFrame
    });
  });

  listeners.on(dom.pauseBtn, 'click', () => {
    runtime.gameboy?.stopClock?.();
    store.setRunningState(false);
    apple2.updateSpeakerAudio(0, 0);
    sim.drainTrace();
    watch.refreshTable();
    apple2.refreshScreen();
    apple2.refreshDebug();
    if (state.activeTab === 'memoryTab') {
      apple2.refreshMemoryView();
    } else if (components.isTabActive()) {
      components.refreshActiveTab();
    }
    store.setUiCyclesPendingState(0);
    sim.refreshStatus();
    log('Simulation paused');
  });

  function refreshTraceMode() {
    // No further simulation poll is guaranteed when tracing stops or the
    // machine is paused. Clear or initialize the wire colors immediately.
    if (state.activeTab === 'componentGraphTab') components.refreshActiveTab();
    sim.refreshStatus();
  }

  listeners.on(dom.traceStartBtn, 'click', () => {
    if (!runtime.sim) {
      return;
    }
    runtime.sim.trace_start();
    runtime.sim.trace_capture();
    sim.drainTrace();
    refreshTraceMode();
  });

  listeners.on(dom.traceStopBtn, 'click', () => {
    if (!runtime.sim) {
      return;
    }
    runtime.sim.trace_stop();
    refreshTraceMode();
  });

  listeners.on(dom.traceClearBtn, 'click', () => {
    if (!runtime.sim) {
      return;
    }
    runtime.sim.trace_clear();
    runtime.parser.reset();
    invalidateWaveforms(runtime);
    sim.refreshStatus();
    log('Trace cleared');
  });

  listeners.on(dom.downloadVcdBtn, 'click', () => {
    if (!runtime.sim) {
      return;
    }
    const vcd = runtime.sim.trace_to_vcd();
    const blob = new Blob([vcd], { type: 'text/plain;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'rhdl_trace.vcd';
    a.click();
    URL.revokeObjectURL(url);
    log('Saved VCD file');
  });

  listeners.on(dom.addWatchBtn, 'click', () => {
    const signal = String(dom.watchSignal?.value || '').trim();
    if (!signal) {
      return;
    }
    watch.addSignal(signal);
    dom.watchSignal.value = '';
  });

  listeners.on(dom.watchList, 'watch-remove', (event: Unsafe) => {
    const name = event?.detail?.name;
    if (!name) {
      return;
    }
    watch.removeSignal(name);
  });

  listeners.on(dom.addBpBtn, 'click', () => {
    if (!runtime.sim) {
      return;
    }

    const signal = String(dom.bpSignal?.value || '').trim();
    const valueRaw = String(dom.bpValue?.value || '').trim();
    if (!signal || !valueRaw) {
      return;
    }

    try {
      watch.addBreakpoint(signal, valueRaw);
      log(`Breakpoint added: ${signal}=${valueRaw}`);
      dom.bpSignal.value = '';
      dom.bpValue.value = '';
    } catch (err) {
      log(err instanceof Error ? err.message : String(err));
    }
  });

  listeners.on(dom.clearBpBtn, 'click', () => {
    watch.clearBreakpoints();
    log('Breakpoints cleared');
  });

  listeners.on(dom.bpList, 'breakpoint-remove', (event: Unsafe) => {
    const name = event?.detail?.name;
    if (!name) {
      return;
    }
    watch.removeBreakpoint(name);
  });

  return () => {
    listeners.dispose();
  };
}
