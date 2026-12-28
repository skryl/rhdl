import { setDomProperty } from '../../../core/lib/dom_updates';

function requireFn(name: string, fn: unknown) {
  if (typeof fn !== 'function') {
    throw new Error(`createApple2UiStateService requires function: ${name}`);
  }
}

export function createApple2UiStateService({
  dom,
  state,
  runtime,
  parsePcLiteral,
  hexWord,
  refreshApple2Screen,
  refreshApple2Debug,
  refreshMemoryView,
  refreshWatchTable,
  refreshStatus
}: Unsafe = {}) {
  if (!dom || !state || !runtime) {
    throw new Error('createApple2UiStateService requires dom/state/runtime');
  }
  requireFn('parsePcLiteral', parsePcLiteral);
  requireFn('hexWord', hexWord);
  requireFn('refreshApple2Screen', refreshApple2Screen);
  requireFn('refreshApple2Debug', refreshApple2Debug);
  requireFn('refreshMemoryView', refreshMemoryView);
  requireFn('refreshWatchTable', refreshWatchTable);
  requireFn('refreshStatus', refreshStatus);

  // The Game Boy debugger supports mapped RAM inspection and direct writes.
  // Its cartridge and boot ROM are managed by the I/O panel.
  const dumpControls = [
    dom.memoryDumpFile, dom.memoryDumpAssetPath, dom.memoryDumpOffset, dom.memoryDumpLoadBtn,
    dom.memoryDumpSaveBtn, dom.memorySnapshotSaveBtn, dom.memoryDumpLoadLastBtn,
    dom.loadKaratekaBtn, dom.memoryResetVector, dom.memoryResetBtn
  ].filter(Boolean);
  let disabledForGameBoy: Array<{ disabled: boolean }> | null = null;
  const gameBoyNotice = 'Game Boy supports memory inspection and RAM writes. Use the I/O tab to open a cartridge or restart.';

  function isApple2UiEnabled() {
    return state.apple2.enabled && !!runtime.sim;
  }

  function updateIoToggleUi() {
    const active = isApple2UiEnabled();
    const ioConfig = state.apple2?.ioConfig || {};
    const displayMode = String(ioConfig.display?.mode || '');
    const supportsHires = displayMode
      ? displayMode === 'apple2'
      : runtime.sim?.runner_kind?.() === 'apple2';
    const supportsColor = supportsHires;
    const supportsSound = ioConfig.sound ? ioConfig.sound.enabled !== false : true;
    const hires = supportsHires && !!state.apple2.displayHires;
    setDomProperty(dom.toggleHires, 'checked', hires);
    setDomProperty(dom.toggleHires, 'disabled', !active || !supportsHires);
    setDomProperty(dom.toggleColor, 'checked', !!state.apple2.displayColor && supportsColor);
    setDomProperty(dom.toggleColor, 'disabled', !active || !supportsColor || !state.apple2.displayHires);
    setDomProperty(dom.toggleSound, 'checked', !!state.apple2.soundEnabled);
    setDomProperty(dom.toggleSound, 'disabled', !active || !supportsSound);
    setDomProperty(dom.apple2TextScreen, 'hidden', active && (displayMode === 'gameboy' || hires));
    setDomProperty(dom.apple2HiresCanvas, 'hidden', !(active && hires));
    const gameBoy = ioConfig.api === 'gameboy';
    if (gameBoy) {
      if (!disabledForGameBoy) {
        disabledForGameBoy = dumpControls.filter(control => !control.disabled);
        for (const control of disabledForGameBoy) control.disabled = true;
        if (dom.memoryDumpAssetTree) dom.memoryDumpAssetTree.inert = true;
      }
      if (dom.memoryDumpStatus?.textContent !== gameBoyNotice) setMemoryDumpStatus(gameBoyNotice);
    } else if (disabledForGameBoy) {
      for (const control of disabledForGameBoy) control.disabled = false;
      disabledForGameBoy = null;
      if (dom.memoryDumpAssetTree) dom.memoryDumpAssetTree.inert = false;
      if (dom.memoryDumpStatus?.textContent === gameBoyNotice) setMemoryDumpStatus('');
    }
  }

  function setMemoryDumpStatus(message: unknown) {
    if (dom.memoryDumpStatus) {
      dom.memoryDumpStatus.textContent = message || '';
    }
  }

  function setMemoryResetVectorInput(value: unknown) {
    if (!dom.memoryResetVector) {
      return;
    }
    const parsed = parsePcLiteral(value);
    dom.memoryResetVector.value = parsed == null ? '' : `0x${hexWord(parsed)}`;
  }

  function refreshApple2UiState() {
    refreshApple2Screen();
    refreshApple2Debug();
    refreshMemoryView();
    refreshWatchTable();
    refreshStatus();
  }

  function formatHex16(value: unknown) {
    return hexWord(value);
  }

  return {
    isApple2UiEnabled,
    updateIoToggleUi,
    setMemoryDumpStatus,
    setMemoryResetVectorInput,
    refreshApple2UiState,
    formatHex16
  };
}
