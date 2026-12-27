import { setDomProperty, setReadoutText } from '../../../core/lib/dom_updates';
import { createSimStatusRuntimeService } from '../services/status_runtime_service';

function requireFn(name: Unsafe, fn: Unsafe) {
  if (typeof fn !== 'function') {
    throw new Error(`createSimStatusController requires function: ${name}`);
  }
}

export function createSimStatusController({
  dom,
  state,
  runtime,
  getBackendDef,
  currentRunnerPreset,
  isApple2UiEnabled,
  updateIoToggleUi,
  scheduleReduxUxSync,
  litRender,
  html
}: Unsafe = {}) {
  if (!dom || !state || !runtime) {
    throw new Error('createSimStatusController requires dom/state/runtime');
  }
  requireFn('updateIoToggleUi', updateIoToggleUi);
  requireFn('scheduleReduxUxSync', scheduleReduxUxSync);
  requireFn('litRender', litRender);
  requireFn('html', html);

  const runtimeService = createSimStatusRuntimeService({
    state,
    runtime,
    getBackendDef,
    currentRunnerPreset,
    isApple2UiEnabled
  });

  function selectedClock() {
    return runtimeService.selectedClock(dom.clockSignal.value);
  }

  function refreshStatus() {
    dom.gameboyPanel?.sync(runtime.gameboy ?? null, state.running, state.activeTab === 'ioTab',
      runtime.throughput?.cyclesPerSecond);
    const snapshot = runtimeService.describeStatus(dom.clockSignal.value);
    setReadoutText(dom.simStatus, snapshot.simStatus);
    setDomProperty(dom.traceStatus, 'textContent', snapshot.traceStatus);
    setDomProperty(dom.backendStatus, 'textContent', snapshot.backendStatus);
    setDomProperty(dom.runnerStatus, 'textContent', snapshot.runnerStatus);
    if (snapshot.apple2KeyStatus != null) setDomProperty(dom.apple2KeyStatus, 'textContent', snapshot.apple2KeyStatus);
    if (snapshot.updateIoToggles) {
      updateIoToggleUi();
    }
    scheduleReduxUxSync(snapshot.syncReason);
  }

  function populateClockSelect() {
    const { options, selected } = runtimeService.listClockOptions(dom.clockSignal.value);
    litRender(
      html`${options.map((entry) => html`
        <option value=${entry.value}>${entry.label}</option>
      `)}`,
      dom.clockSignal
    );
    dom.clockSignal.value = selected;
  }

  return {
    selectedClock,
    maskForWidth: runtimeService.maskForWidth,
    refreshStatus,
    populateClockSelect
  };
}
