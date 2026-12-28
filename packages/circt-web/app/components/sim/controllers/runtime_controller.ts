import { verifyDigest } from '../runtime/execution_plan';
import { supportsRunnerBackend } from '../runtime/backend_defs';
import { initializeTraceCapture } from '../services/trace_control';
import { invalidateWaveforms } from '../../watch/lib/waveform_updates';
import { registerSimulationModule } from '../runtime/simulation_worker';

export function createWasmImportObject() {
  const returnZero = () => 0;

  const envBase = {
    abort: returnZero,
    emscripten_notify_memory_growth: returnZero
  };
  const wasiBase = {
    args_get: returnZero,
    args_sizes_get: returnZero,
    clock_time_get: returnZero,
    environ_get: returnZero,
    environ_sizes_get: returnZero,
    fd_close: returnZero,
    fd_fdstat_get: returnZero,
    fd_read: returnZero,
    fd_seek: returnZero,
    fd_write: returnZero,
    proc_exit: returnZero,
    random_get: returnZero
  };

  const env = new Proxy(envBase, {
    get(target, prop: string) {
      if (Object.prototype.hasOwnProperty.call(target, prop)) {
        return (target as Record<string, unknown>)[prop];
      }
      return returnZero;
    }
  });
  const wasi = new Proxy(wasiBase, {
    get(target, prop: string) {
      if (Object.prototype.hasOwnProperty.call(target, prop)) {
        return (target as Record<string, unknown>)[prop];
      }
      return returnZero;
    }
  });

  return {
    env,
    wasi_snapshot_preview1: wasi
  };
}

function requireFn(name: Unsafe, fn: Unsafe) {
  if (typeof fn !== 'function') {
    throw new Error(`createSimRuntimeController requires function: ${name}`);
  }
}

export function createSimRuntimeController({
  state,
  runtime,
  getBackendDef,
  currentRunnerPreset = null,
  fetchImpl = globalThis.fetch,
  webAssemblyApi = globalThis.WebAssembly
}: Unsafe = {}) {
  if (!state || !runtime) {
    throw new Error('createSimRuntimeController requires state and runtime');
  }
  requireFn('getBackendDef', getBackendDef);
  requireFn('fetchImpl', fetchImpl);
  if (!webAssemblyApi || typeof webAssemblyApi.instantiate !== 'function') {
    throw new Error('createSimRuntimeController requires webAssemblyApi.instantiate');
  }

  function resolveAssetCandidates(path: string) {
    const trimmed = String(path || '').trim();
    if (!trimmed) {
      return [];
    }

    const urls = [trimmed];
    const seen = new Set(urls);
    const addCandidate = (candidate: unknown) => {
      const url = String(candidate || '').trim();
      if (!url || seen.has(url)) {
        return;
      }
      seen.add(url);
      urls.push(url);
    };

    const addFromBase = (base: unknown) => {
      try {
        addCandidate(new URL(trimmed, String(base)).toString());
      } catch (_error) {
        // ignore invalid bases.
      }
    };

    if (typeof document === 'object' && document?.baseURI) {
      addFromBase(document.baseURI);
    }
    if (typeof location === 'object' && location?.href) {
      addFromBase(location.href);
    }
    addFromBase(import.meta.url);

    if (trimmed.startsWith('./')) {
      addCandidate(trimmed.slice(2));
      addCandidate(`/${trimmed.slice(2)}`);
    }

    return urls;
  }

  function resolveBackendDef(backend = state.backend) {
    const def = getBackendDef(backend);
    if (typeof currentRunnerPreset !== 'function') {
      return def;
    }

    const preset = currentRunnerPreset();
    if (preset && !supportsRunnerBackend(preset, backend)) {
      throw new Error(backend + ' has no simulator for ' + preset.id + '. Select the interpreter.');
    }
    const binding = preset?.simulators?.[backend];
    if (binding) {
      return { ...def, wasmPath: binding.path, sha256: binding.sha256 };
    }
    let overridePath = '';

    if (backend === 'compiler') {
      overridePath = String(preset?.compilerWasmPath || '').trim();
    } else if (backend === 'arcilator' || backend === 'verilator') {
      const backendPathKey = backend === 'arcilator' ? 'arcilatorWasmPath' : 'verilatorWasmPath';
      overridePath = String(preset?.[backendPathKey] || '').trim();
    }

    if (!overridePath) {
      return def;
    }

    return {
      ...def,
      wasmPath: overridePath
    };
  }

  async function loadWasmInstance(backend = state.backend) {
    const def = resolveBackendDef(backend);
    const candidateUrls = resolveAssetCandidates(def.wasmPath);
    const importObject = createWasmImportObject();
    let lastResponse: Response | null = null;
    const failures: string[] = [];
    const isUsableResponse = (response: Response) => response.ok || response.status === 0;

    for (const url of candidateUrls) {
      try {
        const response = await fetchImpl(url);
        if (isUsableResponse(response)) {
          try {
            if (!def.sha256 && typeof webAssemblyApi.instantiateStreaming === 'function') {
              try {
                const streamResponse = typeof response.clone === 'function' ? response.clone() : response;
                const result = await webAssemblyApi.instantiateStreaming(streamResponse, importObject);
                return registerSimulationModule(result);
              } catch (_err) {
                // Fall back to instantiate(bytes) for this successful fetch.
              }
            }

            const bytes = await response.arrayBuffer();
            if (def.sha256) verifyDigest(new Uint8Array(bytes), def.sha256, 'Simulator WASM');
            const result = await webAssemblyApi.instantiate(bytes, importObject);
            return registerSimulationModule(result);
          } catch (err: unknown) {
            failures.push(`${url} -> ${err instanceof Error ? err.message : String(err)}`);
            lastResponse = response;
          }
        }

        const detail = response.status === 0
          ? `${response.type}/${response.url || url}`
          : `${response.status}`;
        failures.push(`${url} -> ${detail}`);
        lastResponse = response;
      } catch (err: unknown) {
        failures.push(`${url} -> ${err instanceof Error ? err.message : String(err)}`);
      }
    }

    const status = lastResponse && !lastResponse.ok ? lastResponse.status + ' ' : '';
    throw new Error(`Failed to fetch ${def.wasmPath}: ${status}${failures.join(', ') || 'No usable fetch URL'}`);

  }

  async function ensureBackendInstance(backend = state.backend) {
    if (!(runtime.backendInstances instanceof Map)) {
      runtime.backendInstances = new Map();
    }
    const def = resolveBackendDef(backend);
    const instanceKey = `${backend}::${def.wasmPath}` + (def.sha256 ? '::' + def.sha256 : '');
    if (runtime.backendInstances.has(instanceKey)) {
      runtime.instance = runtime.backendInstances.get(instanceKey);
      return runtime.instance;
    }
    const instance = await loadWasmInstance(backend);
    runtime.backendInstances.set(instanceKey, instance);
    runtime.instance = instance;
    return instance;
  }

  function drainTrace() {
    if (!runtime.sim) {
      return;
    }
    const chunk = runtime.sim.trace_take_live_vcd();
    if (chunk && runtime.parser && typeof runtime.parser.ingest === 'function') {
      runtime.parser.ingest(chunk);
      invalidateWaveforms(runtime);
    }
  }

  function initializeTrace(options: Unsafe = {}) {
    if (!runtime.sim) {
      return;
    }
    const enabled = options?.enabled === true;

    // A resident session initializes its own trace at boot and reset.
    if (!runtime.sim.setTrace) initializeTraceCapture(runtime.sim, enabled);
    if (runtime.parser && typeof runtime.parser.reset === 'function') {
      runtime.parser.reset();
      invalidateWaveforms(runtime);
    }
    drainTrace();
  }

  return {
    loadWasmInstance,
    ensureBackendInstance,
    drainTrace,
    initializeTrace
  };
}
