export function normalizeApple2KeyCode(value: Unsafe) {
  if (value == null) {
    return null;
  }
  let ascii = typeof value === 'number' ? value : String(value).charCodeAt(0);
  if (!Number.isFinite(ascii)) {
    return null;
  }

  if (ascii >= 97 && ascii <= 122) {
    ascii -= 32;
  }
  if (ascii === 10) {
    ascii = 0x0d;
  }
  if (ascii === 127) {
    ascii = 0x08;
  }
  return ascii & 0xff;
}

export function normalizeUartKeyCode(value: Unsafe) {
  if (value == null) {
    return null;
  }
  let ascii = typeof value === 'number' ? value : String(value).charCodeAt(0);
  if (!Number.isFinite(ascii)) {
    return null;
  }
  if (ascii === 10) {
    ascii = 0x0d;
  }
  if (ascii === 127) {
    ascii = 0x08;
  }
  return ascii & 0xff;
}

export function normalizeMappedKeyCode(value: Unsafe, options: Unsafe = {}) {
  const code = normalizeApple2KeyCode(value);
  if (code == null) {
    return null;
  }

  const enterCode = Number.parseInt(options.enterCode, 10);
  const backspaceCode = Number.parseInt(options.backspaceCode, 10);
  let mapped = code;
  if (mapped === 0x0D && Number.isFinite(enterCode)) {
    mapped = enterCode & 0xFF;
  } else if (mapped === 0x08 && Number.isFinite(backspaceCode)) {
    mapped = backspaceCode & 0xFF;
  }

  const upperCase = options.upperCase !== false;
  if (upperCase && mapped >= 97 && mapped <= 122) {
    mapped -= 32;
  }
  if (options.setHighBit) {
    mapped |= 0x80;
  }
  return mapped & 0xFF;
}

function parsePositiveInt(raw: Unsafe, fallback: Unsafe) {
  const parsed = Number.parseInt(raw, 10);
  if (!Number.isFinite(parsed)) {
    return fallback;
  }
  return Math.max(1, parsed);
}

type Slice = (timestamp?: number) => void;
type Schedule = (run: Slice) => void;

function queueClockTask(run: Slice) {
  const { scheduler } = globalThis as typeof globalThis & {
    scheduler?: { postTask: (task: Slice) => Promise<void> };
  };
  if (scheduler?.postTask) void scheduler.postTask(run);
  else setTimeout(run, 0);
}

// Clocks can run faster than repaints. Give input handlers a chance between
// bounded WASM calls and preserve requestAnimationFrame throttling when hidden.
export function scheduleRunFrame(
  runtime: { gameboy?: { pendingSlice?: Slice; paintPending?: boolean } | null }, requestFrame: Schedule, runFrame: Slice,
  queueTask: Schedule = globalThis.document?.hidden === false ? queueClockTask : requestFrame,
  present?: Slice
) {
  const board = runtime.gameboy;
  if (!board) {
    requestFrame(runFrame);
    return;
  }
  const next = (timestamp?: number) => {
    if (runtime.gameboy !== board || board.pendingSlice !== next) return;
    board.pendingSlice = undefined;
    runFrame(timestamp);
  };
  board.pendingSlice = next;
  // Clock the next batch while the browser paints. If hardware reaches
  // VBlank again first, keep that frame on the board until the previous
  // canvas update has had a paint opportunity. Queue work outside RAF.
  const submit = () => {
    if (runtime.gameboy !== board || board.pendingSlice !== next) return;
    if (present) {
      present();
      if (queueTask !== requestFrame) {
        board.paintPending = true;
        requestFrame(() => { board.paintPending = false; });
      }
    }
    queueTask(next);
  };
  if (present && board.paintPending && queueTask !== requestFrame) {
    requestFrame(() => queueTask(submit));
  } else {
    submit();
  }
}

// Autoload runs before the DOM bindings exist. Use the same transition for
// that path and for a click on Run, with a single scheduled frame.
export function startSimulation({
  runtime, state, resetThroughputSampling, setRunningState, refreshStatus, requestFrame, runFrame
}: Unsafe) {
  if (!runtime.sim || state.running) return;
  resetThroughputSampling?.();
  setRunningState(true);
  refreshStatus();
  scheduleRunFrame(runtime, requestFrame, runFrame);
}

export function parseStepTickCount(rawValue: Unsafe) {
  return parsePositiveInt(rawValue, 1);
}

export function parseRunLoopConfig({ runBatchRaw, uiUpdateCyclesRaw }: Unsafe = {}) {
  const batch = parsePositiveInt(runBatchRaw, 20000);
  const uiEvery = parsePositiveInt(uiUpdateCyclesRaw, batch);
  return { batch, uiEvery };
}

export function executeGenericRunBatch({
  runtime,
  state,
  batch,
  selectedClock,
  setCycleState,
  checkBreakpoints
}: Unsafe = {}) {
  let hit = null;
  let cyclesRan = 0;
  const clk = selectedClock();
  for (let i = 0; i < batch; i += 1) {
    if (clk) {
      runtime.sim.run_clock_ticks(clk, 1);
    } else {
      runtime.sim.run_ticks(1);
    }
    setCycleState(state.cycle + 1);
    cyclesRan += 1;

    hit = checkBreakpoints();
    if (hit) {
      break;
    }
  }
  return { cyclesRan, hit };
}

export function shouldRefreshUiAfterRun({
  state,
  hit,
  uiEvery,
  isComponentTabActive,
  traceFollowEnabled = true
}: Unsafe = {}) {
  if (!state.running || hit) {
    return true;
  }
  return traceFollowEnabled && (
    state.uiCyclesPending >= uiEvery
    || state.activeTab === 'memoryTab'
    || isComponentTabActive()
  );
}
