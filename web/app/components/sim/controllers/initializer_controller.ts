import { bindPlan, readExecutionPlan } from '../runtime/execution_plan';
import { WorkerSimulator } from '../runtime/worker_simulator';
import {
  resolveInitializationContext,
  resetSimulatorSession,
  seedDefaultWatchSignals,
  loadDefaultSrcmapAsset,
  initializeApple2Mode
} from '../services/initializer_runtime_service';

function requireFn(name: Unsafe, fn: Unsafe) {
  if (typeof fn !== 'function') {
    throw new Error(`createSimInitializerController requires function: ${name}`);
  }
}

function resolveTraceEnabledOnLoad(preset: Unsafe = null) {
  if (!preset || typeof preset !== 'object') {
    return false;
  }
  if (Object.prototype.hasOwnProperty.call(preset, 'traceEnabledOnLoad')) {
    return preset.traceEnabledOnLoad === true;
  }
  const defaults = preset.defaults;
  if (defaults && typeof defaults === 'object' && Object.prototype.hasOwnProperty.call(defaults, 'traceEnabled')) {
    return defaults.traceEnabled === true;
  }
  return false;
}

export function createSimInitializerController({
  dom,
  state,
  runtime,
  appStore,
  storeActions,
  parseIrMeta,
  getRunnerPreset,
  setRunnerPresetState,
  setComponentSourceBundle,
  setComponentSchematicBundle,
  ensureBackendInstance,
  createSimulator,
  setCycleState,
  setUiCyclesPendingState,
  setRunningState,
  updateApple2SpeakerAudio,
  setMemoryDumpStatus,
  setMemoryResetVectorInput,
  initializeTrace,
  populateClockSelect,
  addWatchSignal,
  selectedClock,
  renderWatchList,
  renderBreakpointList,
  refreshWatchTable,
  refreshApple2Screen,
  refreshApple2Debug,
  refreshMemoryView,
  setComponentSourceOverride,
  clearComponentSourceOverride,
  rebuildComponentExplorer,
  refreshStatus,
  log,
  fetchImpl = globalThis.fetch,
  requestFrame = globalThis.requestAnimationFrame,
  setTimeoutImpl = globalThis.setTimeout
}: Unsafe = {}) {
  if (!dom || !state || !runtime || !appStore || !storeActions) {
    throw new Error('createSimInitializerController requires dom/state/runtime/appStore/storeActions');
  }
  requireFn('parseIrMeta', parseIrMeta);
  requireFn('getRunnerPreset', getRunnerPreset);
  requireFn('setRunnerPresetState', setRunnerPresetState);
  requireFn('setComponentSourceBundle', setComponentSourceBundle);
  requireFn('setComponentSchematicBundle', setComponentSchematicBundle);
  requireFn('ensureBackendInstance', ensureBackendInstance);
  requireFn('createSimulator', createSimulator);
  requireFn('setCycleState', setCycleState);
  requireFn('setUiCyclesPendingState', setUiCyclesPendingState);
  requireFn('setRunningState', setRunningState);
  requireFn('updateApple2SpeakerAudio', updateApple2SpeakerAudio);
  requireFn('setMemoryDumpStatus', setMemoryDumpStatus);
  requireFn('setMemoryResetVectorInput', setMemoryResetVectorInput);
  requireFn('initializeTrace', initializeTrace);
  requireFn('populateClockSelect', populateClockSelect);
  requireFn('addWatchSignal', addWatchSignal);
  requireFn('selectedClock', selectedClock);
  requireFn('renderWatchList', renderWatchList);
  requireFn('renderBreakpointList', renderBreakpointList);
  requireFn('refreshWatchTable', refreshWatchTable);
  requireFn('refreshApple2Screen', refreshApple2Screen);
  requireFn('refreshApple2Debug', refreshApple2Debug);
  requireFn('refreshMemoryView', refreshMemoryView);
  requireFn('setComponentSourceOverride', setComponentSourceOverride);
  requireFn('clearComponentSourceOverride', clearComponentSourceOverride);
  requireFn('rebuildComponentExplorer', rebuildComponentExplorer);
  requireFn('refreshStatus', refreshStatus);
  requireFn('log', log);
  requireFn('fetchImpl', fetchImpl);

  async function waitForUiPaint() {
    await new Promise<void>((resolve) => {
      let settled = false;
      const finish = () => {
        if (settled) {
          return;
        }
        settled = true;
        resolve();
      };
      const fallbackTimer = (typeof globalThis.setTimeout === 'function')
        ? globalThis.setTimeout(finish, 120)
        : null;
      const finishWithFallbackClear = () => {
        if (fallbackTimer != null && typeof globalThis.clearTimeout === 'function') {
          globalThis.clearTimeout(fallbackTimer);
        }
        finish();
      };
      if (typeof requestFrame === 'function') {
        requestFrame(() => {
          if (typeof setTimeoutImpl === 'function') {
            setTimeoutImpl(finishWithFallbackClear, 0);
          } else {
            finishWithFallbackClear();
          }
        });
        return;
      }
      if (typeof setTimeoutImpl === 'function') {
        setTimeoutImpl(finishWithFallbackClear, 0);
        return;
      }
      finishWithFallbackClear();
    });
  }

  let generation = 0;
  let opening: WorkerSimulator | undefined;

  function handleWorkerFailure(sim: WorkerSimulator, error: Error) {
    if (runtime.sim !== sim) return;
    setRunningState(false);
    runtime.sim = null;
    runtime.irMeta = null;
    updateApple2SpeakerAudio(0, 0);
    appStore.dispatch(storeActions.watchClear());
    appStore.dispatch(storeActions.breakpointClear());
    renderWatchList();
    renderBreakpointList();
    refreshWatchTable();
    runtime.workerError = 'Simulation worker stopped. Reload the runner. ' + error.message;
    refreshStatus();
    log(runtime.workerError);
  }

  async function initializeSimulator(options: Unsafe = {}) {
    const request = ++generation;
    opening?.destroy();
    opening = undefined;
    const isCurrent = () => request === generation;
    const shouldYieldToUi = options.yieldToUi === true;
    const deferComponentExplorerRebuild = options.deferComponentExplorerRebuild === true;
    const transferChunkBytes = Number.parseInt(options.transferChunkBytes, 10);
    const parsedChunkBytes = Number.isFinite(transferChunkBytes) && transferChunkBytes > 0
      ? transferChunkBytes
      : undefined;
    if (shouldYieldToUi) {
      await waitForUiPaint();
      // Resolving the context also updates the visible source editor.
      if (!isCurrent()) return false;
    }
    const initContext = resolveInitializationContext({
      options,
      dom,
      state,
      getRunnerPreset,
      parseIrMeta,
      log
    });
    if (!initContext) {
      log('No IR JSON provided');
      return;
    }
    if (shouldYieldToUi) {
      await waitForUiPaint();
    }
    const {
      simJson,
      preset,
      simMeta,
      explorerSource,
      explorerMeta
    } = initContext;
    const gameBoy = preset.io?.api === 'gameboy';
    if (!isCurrent()) return false;
    setRunnerPresetState(preset.id);
    setComponentSourceBundle(options.componentSourceBundle || null);
    setComponentSchematicBundle(options.componentSchematicBundle || null);

    try {
      if (shouldYieldToUi) {
        await waitForUiPaint();
        if (!isCurrent()) return false;
      }
      // Always re-resolve backend instance so runner-specific compiler wasm paths
      // (e.g. mos6502/gameboy/cpu8bit) are honored when switching presets.
      const backend = state.backend;
      const binding = preset.simulators?.[backend];
      if (binding && typeof document !== 'undefined' && typeof Worker === 'undefined') {
        throw new Error('Web Workers are required to run this simulator.');
      }
      const plan = await readExecutionPlan(simMeta.ir ?? {}, binding, fetchImpl);
      if (!isCurrent()) return false;
      const selectedInstance = await ensureBackendInstance(backend);
      if (shouldYieldToUi) {
        await waitForUiPaint();
      }
      if (!isCurrent()) return false;
      bindPlan(selectedInstance ?? runtime.instance, plan);
      dom.gameboyPanel?.sync(null, false, false);
      const useWorker = !gameBoy && typeof document !== 'undefined';
      const traceEnabled = resolveTraceEnabledOnLoad(preset);
      runtime.workerFallback = false;
      runtime.workerError = null;
      resetSimulatorSession({
        runtime,
        state,
        appStore,
        storeActions,
        createSimulator: useWorker ? () => null : createSimulator,
        backend,
        simJson,
        simMeta,
        setCycleState,
        setUiCyclesPendingState,
        setRunningState,
        updateApple2SpeakerAudio,
        setMemoryDumpStatus,
        setMemoryResetVectorInput
      });
      if (shouldYieldToUi && !gameBoy) {
        await waitForUiPaint();
        if (!isCurrent()) return false;
      }

      let metadata;
      if (useWorker) {
        const instance = selectedInstance ?? runtime.instance;
        try {
          if (typeof Worker === 'undefined') throw new Error('Web Workers are unavailable.');
          const candidate: WorkerSimulator = new WorkerSimulator(
            { instance, ir: simJson, backend },
            {
              preset, names: simMeta.names, clocks: simMeta.clockCandidates ?? simMeta.clocks,
              baseURL: document.baseURI, transferChunkBytes: parsedChunkBytes, traceEnabled
            },
            error => handleWorkerFailure(candidate, error)
          );
          opening = candidate;
          metadata = await candidate.boot();
          if (!isCurrent()) return false;
          const context = { apple2: { sourceMap: null } };
          await loadDefaultSrcmapAsset({ state: context, preset, fetchImpl, log });
          if (!isCurrent()) return false;
          if (candidate.closed) throw new Error('Worker closed during startup.');
          runtime.sim = candidate;
          opening = undefined;
          Object.assign(state.apple2, metadata.io, context.apple2);
          for (const message of metadata.log) log(message);
        } catch (error) {
          if (!isCurrent()) return false;
          opening?.destroy();
          opening = undefined;
          if (binding) throw error;
          metadata = undefined;
          runtime.workerFallback = true;
          log('Simulation worker unavailable at startup. Using the main thread. ' +
            (error instanceof Error ? error.message : String(error)));
          runtime.sim = createSimulator(instance, simJson, backend);
        }
      }

      initializeTrace({ enabled: traceEnabled });
      populateClockSelect();
      seedDefaultWatchSignals({ runtime, simMeta, addWatchSignal, selectedClock });
      if (metadata) {
        for (const name of metadata.watches) addWatchSignal(name);
      } else {
        const initialized = await initializeApple2Mode({
          runtime,
          simJson,
          state,
          preset,
          addWatchSignal,
          isCurrent,
          transferChunkBytes: parsedChunkBytes,
          yieldControl: shouldYieldToUi ? waitForUiPaint : null,
          fetchImpl,
          log
        });
        if (!isCurrent() || initialized === false) return false;
      }
      if (gameBoy && runtime.gameboy) setCycleState(runtime.gameboy.startDots);

      renderWatchList();
      renderBreakpointList();
      refreshWatchTable();
      refreshApple2Screen();
      refreshApple2Debug();
      refreshMemoryView();
      if (explorerSource !== simJson) {
        setComponentSourceOverride(explorerSource, explorerMeta);
      } else {
        clearComponentSourceOverride();
      }
      if (!deferComponentExplorerRebuild) {
        rebuildComponentExplorer(explorerMeta, explorerSource);
      }
      refreshStatus();
      log('Simulator initialized');
    } catch (err) {
      if (!isCurrent()) return false;
      const message = `Initialization failed: ${err instanceof Error ? err.message : String(err)}`;
      log(message);
      if (gameBoy || typeof document !== 'undefined') {
        if (!runtime.sim) {
          runtime.irMeta = null;
          appStore.dispatch(storeActions.watchClear());
          renderWatchList();
          refreshStatus();
        }
        if (dom.simStatus) dom.simStatus.textContent = message;
        return false;
      }
    }
  }

  return {
    initializeSimulator
  };
}
