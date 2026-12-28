import { boundPlan } from './execution_plan';

// A WASM module can be structured-cloned without a second fetch, compile,
// shared memory or cross-origin isolation. The worker gets its own instance.
const modules = new WeakMap<WebAssembly.Instance, WebAssembly.Module>();

export function registerSimulationModule(source: WebAssembly.WebAssemblyInstantiatedSource) {
  if (source.module && typeof source.instance === 'object') modules.set(source.instance, source.module);
  return source.instance;
}

export interface SimulationSource {
  instance: WebAssembly.Instance;
  ir: string;
  backend: string;
}

export interface WorkerInit<Init> extends Omit<SimulationSource, 'instance'> {
  module: WebAssembly.Module;
  plan?: Uint8Array;
  init: Init;
}

function openWorker(entry: string) {
  return new Worker(new URL(entry, document.baseURI), { type: 'module' });
}

// A machine adapter owns its board-specific messages, bounded queue and
// state handoff. The transport guarantees that stale results can't be
// delivered after destroy(), including an already queued event.
export class SimulationWorker<Init, Command, Result> {
  private endpoint: Worker | null;
  private watchdog?: ReturnType<typeof setTimeout>;

  constructor(
    entry: string, source: SimulationSource, init: Init,
    receive: (result: Result) => void, private readonly failed: (error: Error) => void,
    open = openWorker
  ) {
    const module = modules.get(source.instance);
    if (!module) throw new Error('Selected simulator has no transferable WASM module');
    const worker = this.endpoint = open(entry);
    worker.onmessage = (event: MessageEvent<Result>) => {
      if (!this.endpoint) return;
      clearTimeout(this.watchdog);
      receive(event.data);
    };
    worker.onerror = event => {
      event.preventDefault();
      this.fail(new Error(event.message || 'Simulation worker failed'));
    };
    worker.addEventListener('messageerror', () => this.fail(new Error('Failed to receive simulation worker reply')));
    try {
      const { ir, backend } = source;
      const plan = boundPlan(source.instance);
      worker.postMessage({ module, ir, backend, init, ...(plan && { plan }) } satisfies WorkerInit<Init>);
      this.watchdog = setTimeout(() => this.fail(new Error('Simulation worker timed out')), 30000);
    } catch (error) {
      this.destroy();
      throw error;
    }
  }

  post(command: Command, transfer: Transferable[] = []) {
    try {
      this.endpoint?.postMessage(command, transfer);
    } catch (error) {
      this.fail(error instanceof Error ? error : new Error(String(error)));
    }
  }

  private fail(error: Error) {
    if (!this.endpoint) return;
    this.destroy();
    this.failed(error);
  }

  destroy() {
    clearTimeout(this.watchdog);
    this.endpoint?.terminate();
    this.endpoint = null;
  }
}
