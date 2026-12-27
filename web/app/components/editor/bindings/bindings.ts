// @ts-nocheck
import { createListenerGroup } from '../../../core/bindings/listener_group';
import { formatValue } from '../../../core/lib/numeric_utils';
import { waveformFontFamily, waveformPalette } from '../../../core/lib/theme_utils';
import { setupWaveformP5 } from '../../watch/ui/waveform_panel';
import { createTerminalSessionService } from '../../terminal/services/session_service';
import { createMirbCommandRunner } from '../../terminal/services/mirb_runner_service';

const DEFAULT_EDITOR_SOURCE = [
  '# RHDL Editor',
  "puts 'Editor ready'",
  '',
  '# Write Ruby and press Execute.'
].join('\n');

const EDITOR_FILE_PATH = '/workspace/editor.rb';
const MIRB_PRELUDE = "require 'rhdl'";
const DEFAULT_VIM_MODULE_PATH = './assets/pkg/vimwasm.js';
const DEFAULT_VIM_WORKER_PATH = './assets/pkg/vim.js';

const EXPORT_TIMEOUT_MS = 3500;

function isTerminalTextEntryKey(event: unknown) {
  if (!event || typeof event.key !== 'string') {
    return false;
  }
  if (event.ctrlKey || event.metaKey || event.altKey) {
    return false;
  }
  return event.key.length === 1;
}

function normalizedText(value: unknown) {
  return String(value || '').replace(/\r/g, '').trim();
}

function resolveAssetUrl(path: unknown, { documentRef, globalRef }: unknown = {}) {
  const base = documentRef?.baseURI || globalRef?.location?.href || 'http://localhost/';
  try {
    return new URL(path, base).href;
  } catch (_err: unknown) {
    return String(path || '');
  }
}

function buildMirbSessionReplaySource(lines: unknown[] = []) {
  const encodedLines = lines.map((line: unknown) => JSON.stringify(String(line ?? ''))).join(',');
  return [
    '__rhdl_session_binding__ = binding',
    '__rhdl_session_value__ = nil',
    'begin',
    `  [${encodedLines}].each do |__rhdl_session_line__|`,
    "    __rhdl_session_value__ = eval(__rhdl_session_line__, __rhdl_session_binding__, '(rhdl-session)', 1)",
    '  end',
    '  puts "__RHDL_SESSION_RESULT__:" + __rhdl_session_value__.inspect',
    'rescue => __rhdl_session_error__',
    '  puts "__RHDL_SESSION_ERROR__:" + __rhdl_session_error__.message + " (" + __rhdl_session_error__.class.to_s + ")"',
    'end'
  ].join('\n');
}

function decodeUtf8(buffer: unknown) {
  if (!(buffer instanceof ArrayBuffer)) {
    return '';
  }
  if (typeof TextDecoder !== 'function') {
    return '';
  }
  return new TextDecoder().decode(new Uint8Array(buffer));
}

function collectUniqueSignalNames(runtime: unknown) {
  if (!runtime?.sim) {
    return [];
  }
  const inputs = Array.isArray(runtime.sim.input_names?.()) ? runtime.sim.input_names() : [];
  const outputs = Array.isArray(runtime.sim.output_names?.()) ? runtime.sim.output_names() : [];
  const seen = new Set();
  const names = [];
  for (const raw of [...inputs, ...outputs]) {
    const name = String(raw || '').trim();
    if (!name || seen.has(name)) {
      continue;
    }
    seen.add(name);
    names.push(name);
  }
  return names;
}

async function loadVimWasmModule({
  documentRef = globalThis.document,
  globalRef = globalThis,
  fetchImpl = globalThis.fetch
}: unknown = {}) {
  const moduleUrl = resolveAssetUrl(DEFAULT_VIM_MODULE_PATH, { documentRef, globalRef });
  if (typeof fetchImpl === 'function') {
    const response = await fetchImpl(moduleUrl);
    if (!response.ok) {
      throw new Error(`Missing vim.wasm module asset: ${new URL(moduleUrl).pathname}`);
    }
  }
  return import(moduleUrl);
}

function setEditorStatus(dom: unknown, message: unknown, level = 'info') {
  if (!dom?.editorStatus) {
    return;
  }
  dom.editorStatus.textContent = String(message || '');
  dom.editorStatus.dataset.level = String(level || 'info');
}

function setEditorTraceMeta(dom: unknown, message: unknown) {
  if (!dom?.editorTraceMeta) {
    return;
  }
  dom.editorTraceMeta.textContent = String(message || '');
}

function toggleEditorFallback(dom: unknown, showFallback: unknown) {
  if (!dom?.editorFallback || !dom?.editorVimWrap) {
    return;
  }
  dom.editorFallback.hidden = !showFallback;
  dom.editorVimWrap.classList.toggle('is-unavailable', !!showFallback);
}

export function bindEditorBindings({
  dom,
  state,
  runtime,
  sim,
  watch,
  log,
  documentRef = globalThis.document,
  windowRef = globalThis.window,
  requestFrame = globalThis.requestAnimationFrame || ((cb: unknown) => setTimeout(cb, 0))
}: unknown = {}) {
  if (!dom || !state || !runtime) {
    return () => {};
  }
  if (!dom.editorTab || !dom.editorTerminalOutput || !dom.editorExecuteBtn) {
    return () => {};
  }

  const listeners = createListenerGroup();
  const runMirb = createMirbCommandRunner({ documentRef });
  const eventCtor = windowRef?.Event || globalThis.Event;
  const editorTerminalState = {
    terminal: {
      history: [],
      historyIndex: 0,
      busy: false,
      lines: [],
      inputBuffer: ''
    }
  };
  const mirbSession: { ready: boolean; lines: unknown[] } = {
    ready: false,
    lines: []
  };
  const vimState: { instance: unknown; sourceCache: string; pendingExport: unknown } = {
    instance: null,
    sourceCache: '',
    pendingExport: null
  };

  if (dom.editorFallback && !String(dom.editorFallback.value || '').trim()) {
    dom.editorFallback.value = DEFAULT_EDITOR_SOURCE;
  }
  vimState.sourceCache = String(dom.editorFallback?.value || DEFAULT_EDITOR_SOURCE);

  let waveformInstance = null;
  let terminalSession: unknown = null;
  let disposed = false;

  function emitResize() {
    if (!windowRef || typeof windowRef.dispatchEvent !== 'function') {
      return;
    }
    if (typeof eventCtor !== 'function') {
      return;
    }
    windowRef.dispatchEvent(new eventCtor('resize'));
  }

  function resetMirbSession() {
    mirbSession.ready = false;
    mirbSession.lines = [];
  }

  async function ensureMirbSessionReady() {
    if (mirbSession.ready) {
      return;
    }
    mirbSession.lines = [MIRB_PRELUDE];
    await runMirb(buildMirbSessionReplaySource(mirbSession.lines));
    mirbSession.ready = true;
  }

  async function runMirbChunk(sourceChunk: unknown) {
    const code = String(sourceChunk || '').replace(/\r/g, '').trim();
    if (!code) {
      return null;
    }
    if (code === 'exit' || code === 'quit') {
      resetMirbSession();
      return 'mirb session closed';
    }

    await ensureMirbSessionReady();
    mirbSession.lines.push(code);
    const result = await runMirb(buildMirbSessionReplaySource(mirbSession.lines));
    const stdout = normalizedText(result?.stdout);
    const stderr = normalizedText(result?.stderr);
    const exitCode = Number(result?.exitCode || 0);
    const combined = [stdout, stderr].filter(Boolean).join('\n');

    const errorMatch = combined.match(/__RHDL_SESSION_ERROR__:(.+)/);
    if (errorMatch) {
      mirbSession.lines.pop();
      return errorMatch[1].trim();
    }
    const resultMatch = combined.match(/__RHDL_SESSION_RESULT__:(.+)/);
    if (resultMatch) {
      return `=> ${resultMatch[1].trim()}`;
    }

    const lines = [];
    if (stdout) {
      lines.push(stdout);
    }
    if (stderr) {
      lines.push(stderr);
    }
    if (lines.length === 0 && exitCode !== 0) {
      lines.push(`(mirb exit ${exitCode})`);
    }
    return lines.join('\n');
  }

  function syncEditorWatchesToIo() {
    if (!runtime.sim || !watch) {
      return [];
    }
    const names = collectUniqueSignalNames(runtime);
    const target = new Set(names);
    const existing: unknown[] = state.watches instanceof Map ? Array.from(state.watches.keys()) : [];
    for (const name of existing) {
      if (!target.has(name)) {
        watch.removeSignal?.(name);
      }
    }
    for (const name of names) {
      watch.addSignal?.(name);
    }
    return names;
  }

  function refreshEditorTrace() {
    if (!runtime.sim) {
      return;
    }
    try {
      if (runtime.sim.trace_enabled?.() && typeof runtime.sim.trace_capture === 'function') {
        runtime.sim.trace_capture();
      }
    } catch (_err: unknown) {
      // Ignore trace capture failures in unsupported runtimes.
    }
    sim?.drainTrace?.();
    watch?.refreshTable?.();
    emitResize();
  }

  async function syncIoAndTraceFromEditorRun() {
    const names = syncEditorWatchesToIo();
    refreshEditorTrace();
    if (names.length > 0) {
      setEditorTraceMeta(dom, `Tracing ${names.length} IO signals`);
    } else {
      setEditorTraceMeta(dom, 'Initialize simulator to trace IO signals');
    }
  }

  async function runEditorTerminalCommand(rawLine: unknown) {
    const line = String(rawLine || '').trim();
    if (!line) {
      return;
    }
    const result = await runMirbChunk(line);
    if (result) {
      terminalSession.writeLine(result);
    }
    await syncIoAndTraceFromEditorRun();
  }

  terminalSession = createTerminalSessionService({
    dom: {
      terminalOutput: dom.editorTerminalOutput,
      terminalInput: dom.editorTerminalOutput
    },
    state: editorTerminalState,
    requestFrame,
    runCommand: runEditorTerminalCommand,
    refreshStatus: () => {
      setEditorStatus(dom, mirbSession.ready ? 'mirb session ready' : 'mirb session idle');
    }
  });

  terminalSession.writeLine('Editor terminal ready. Type Ruby or press Execute.');

  function focusEditorTerminal() {
    terminalSession.focusInput();
  }

  listeners.on(dom.editorTerminalOutput, 'keydown', async (event: unknown) => {
    if (event.key === 'Enter') {
      event.preventDefault();
      await terminalSession.submitInput();
      return;
    }
    if (event.key === 'ArrowUp') {
      event.preventDefault();
      terminalSession.historyNavigate(-1);
      return;
    }
    if (event.key === 'ArrowDown') {
      event.preventDefault();
      terminalSession.historyNavigate(1);
      return;
    }
    if (event.key === 'Backspace') {
      event.preventDefault();
      terminalSession.backspaceInput();
      return;
    }
    if (
      event.key === 'ArrowLeft'
      || event.key === 'ArrowRight'
      || event.key === 'Home'
      || event.key === 'End'
      || event.key === 'PageUp'
      || event.key === 'PageDown'
    ) {
      event.preventDefault();
      terminalSession.focusInput();
      return;
    }
    if (isTerminalTextEntryKey(event)) {
      event.preventDefault();
      terminalSession.appendInput(event.key);
    }
  });

  listeners.on(dom.editorTerminalOutput, 'paste', (event: unknown) => {
    const pasted = String(event.clipboardData?.getData('text') || '');
    if (!pasted) {
      return;
    }
    event.preventDefault();
    terminalSession.appendInput(pasted);
  });

  listeners.on(dom.editorTerminalOutput, 'focus', () => {
    focusEditorTerminal();
  });

  listeners.on(dom.editorTerminalOutput, 'mousedown', () => {
    setTimeout(() => {
      focusEditorTerminal();
    }, 0);
  });

  if (dom.editorTraceWrap && typeof (globalThis as unknown).p5 === 'function') {
    try {
      waveformInstance = setupWaveformP5({
        dom,
        state,
        runtime,
        mountElement: dom.editorTraceWrap,
        runtimeKey: 'editorWaveformP5',
        waveformFontFamily,
        waveformPalette,
        formatValue,
        p5Ctor: (globalThis as unknown).p5
      });
    } catch (err: unknown) {
      log(`Editor trace view unavailable: ${err?.message || err}`);
    }
  }

  function resolveVimExport(fullpath: unknown, contents: unknown) {
    const source = decodeUtf8(contents);
    if (source) {
      vimState.sourceCache = source;
      if (dom.editorFallback) {
        dom.editorFallback.value = source;
      }
    }
    const pending = vimState.pendingExport;
    if (!pending) {
      return;
    }
    const matches = fullpath === pending.path || String(fullpath || '').endsWith('/editor.rb');
    if (!matches) {
      return;
    }
    vimState.pendingExport = null;
    clearTimeout(pending.timeoutId);
    pending.resolve(source || vimState.sourceCache);
  }

  async function exportVimSource() {
    if (!vimState.instance) {
      return String(dom.editorFallback?.value || vimState.sourceCache || '');
    }
    const exported = await new Promise((resolve) => {
      const timeoutId = setTimeout(() => {
        if (vimState.pendingExport) {
          vimState.pendingExport = null;
        }
        resolve(String(vimState.sourceCache || dom.editorFallback?.value || ''));
      }, EXPORT_TIMEOUT_MS);
      vimState.pendingExport = {
        path: EDITOR_FILE_PATH,
        timeoutId,
        resolve
      };
      vimState.instance.cmdline(`write! ${EDITOR_FILE_PATH}`).catch(() => {
        clearTimeout(timeoutId);
        vimState.pendingExport = null;
        resolve(String(vimState.sourceCache || dom.editorFallback?.value || ''));
      });
    });
    return String(exported || '');
  }

  async function readEditorSource() {
    if (vimState.instance) {
      const source = await exportVimSource();
      if (source) {
        return source;
      }
    }
    return String(dom.editorFallback?.value || vimState.sourceCache || '');
  }

  async function executeEditorSource() {
    const source = String(await readEditorSource()).replace(/\r/g, '').trim();
    if (!source) {
      terminalSession.writeLine('error: editor buffer is empty');
      return;
    }
    if (editorTerminalState.terminal.busy) {
      terminalSession.writeLine('busy: previous command still running');
      return;
    }
    editorTerminalState.terminal.busy = true;
    terminalSession.writeLine('$ irb <editor-buffer>');
    try {
      const result = await runMirbChunk(source);
      if (result) {
        terminalSession.writeLine(result);
      }
    } catch (err: unknown) {
      terminalSession.writeLine(`error: ${err?.message || err}`);
    } finally {
      editorTerminalState.terminal.busy = false;
      await syncIoAndTraceFromEditorRun();
      focusEditorTerminal();
    }
  }

  listeners.on(dom.editorExecuteBtn, 'click', () => {
    void executeEditorSource();
  });

  listeners.on(dom.editorTab, 'click', () => {
    requestFrame(() => {
      emitResize();
    });
  });

  // Vim measures its canvas and scrolls it during startup. A hidden tab has
  // zero area, so creating the worker there makes its first drawImage fail.
  let vimLoading = false;
  let resizeVim: (() => void) | undefined;
  const visible = () => dom.editorVimCanvas?.clientWidth > 0 && dom.editorVimCanvas?.clientHeight > 0;
  const observer = windowRef?.ResizeObserver && dom.editorVimCanvas
    ? new windowRef.ResizeObserver(() => {
      if (resizeVim) resizeVim();
      else void startVim();
    })
    : null;

  async function startVim() {
    if (disposed || vimLoading || !visible()) return;
    vimLoading = true;
    try {
      const mod = await loadVimWasmModule({ documentRef, globalRef: windowRef });
      if (disposed || !visible()) {
        vimLoading = false;
        return;
      }
      observer?.disconnect();
      const compatibilityError = typeof mod.checkBrowserCompatibility === 'function'
        ? mod.checkBrowserCompatibility()
        : null;
      if (compatibilityError) {
        toggleEditorFallback(dom, true);
        setEditorStatus(dom, `vim.wasm unavailable: ${compatibilityError}`, 'warn');
        return;
      }
      if (!dom.editorVimCanvas || !dom.editorVimInput) {
        toggleEditorFallback(dom, true);
        setEditorStatus(dom, 'vim.wasm unavailable: editor canvas/input missing', 'warn');
        return;
      }

      const workerScriptUrl = resolveAssetUrl(DEFAULT_VIM_WORKER_PATH, { documentRef, globalRef: windowRef });
      const vim = new mod.VimWasm({
        canvas: dom.editorVimCanvas,
        input: dom.editorVimInput,
        workerScriptPath: workerScriptUrl
      });
      vim.onError = (err: unknown) => {
        setEditorStatus(dom, `vim.wasm error: ${err?.message || err}`, 'warn');
      };
      vim.onFileExport = (fullpath: unknown, contents: unknown) => {
        resolveVimExport(fullpath, contents);
      };
      vim.onVimInit = () => {
        // The packaged Vim resizer waits 500 ms after a window resize.
        // By then a tab change can shrink its canvas to 0 × 0. Use the
        // element's actual size and keep the last buffer while hidden.
        const resizer = vim.screen?.resizer;
        if (observer && resizer?.onVimExit && resizer.doResize) {
          resizer.onVimExit(); // Unregister only the window resize listener.
          if (disposed) return;
          const canvas = dom.editorVimCanvas;
          resizeVim = () => {
            const { width, height } = canvas.getBoundingClientRect();
            if (!width || !height) return;
            const scale = windowRef.devicePixelRatio || 1;
            if (canvas.width !== Math.floor(width * scale) || canvas.height !== Math.floor(height * scale)) {
              resizer.doResize();
            }
          };
          observer.observe(canvas);
          listeners.on(windowRef, 'resize', resizeVim);
        }
        setEditorStatus(dom, 'vim.wasm ready', 'ok');
      };
      vim.start({
        dirs: ['/workspace'],
        files: {
          [EDITOR_FILE_PATH]: dom.editorFallback?.value ?? vimState.sourceCache
        },
        cmdArgs: [EDITOR_FILE_PATH]
      });
      vimState.instance = vim;
      toggleEditorFallback(dom, false);
      setEditorStatus(dom, 'Loading vim.wasm...', 'info');

      listeners.on(dom.editorVimCanvas, 'mousedown', () => {
        vim.focus();
      });
      listeners.on(dom.editorVimInput, 'focus', () => {
        vim.focus();
      });
    } catch (err: unknown) {
      toggleEditorFallback(dom, true);
      setEditorStatus(dom, `vim.wasm unavailable: ${err?.message || err}`, 'warn');
      log(`Editor vim.wasm init failed: ${err?.message || err}`);
    }
  }

  if (observer) {
    observer.observe(dom.editorVimCanvas);
  } else {
    listeners.on(windowRef, 'resize', () => { void startVim(); });
    void startVim();
  }
  setEditorTraceMeta(dom, 'Initialize simulator to trace IO signals');
  requestFrame(() => {
    focusEditorTerminal();
  });

  return () => {
    disposed = true;
    observer?.disconnect();
    listeners.dispose();
    if (terminalSession && typeof terminalSession.dispose === 'function') {
      terminalSession.dispose();
    }
    if (vimState.instance && typeof vimState.instance.cmdline === 'function') {
      vimState.instance.cmdline('qall!').catch(() => {});
    }
    if (waveformInstance && typeof waveformInstance.remove === 'function') {
      waveformInstance.remove();
    }
  };
}
