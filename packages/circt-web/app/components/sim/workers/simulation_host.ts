import { createWasmImportObject } from '../controllers/runtime_controller';
import type { WorkerInit } from '../runtime/simulation_worker';
import { WasmIrSimulator } from '../runtime/wasm_ir_simulator';

type Response<Result> = { output: Result; transfer?: Transferable[] };
type Handler<Command, Result> = (command: Command) => Response<Result> | Promise<Response<Result>>;

function publish<Result>({ output, transfer = [] }: Response<Result>) {
  globalThis.postMessage(output, { transfer });
}

// Set up one independent instance of exactly the module loaded in this tab.
// Commands are processed sequentially. An uncaught exception is delivered
// to the owning SimulationWorker, which terminates this worker on failure.
export function installSimulationWorker<Init, Command, Result>(
  initialize: (sim: WasmIrSimulator, init: Init) => Handler<Command, Result>
) {
  let handle: Handler<Command, Result> | undefined;
  globalThis.onmessage = ({ data }: MessageEvent) => {
    if (!handle) {
      const { module, ir, backend, init, plan } = data as WorkerInit<Init>;
      const sim = new WasmIrSimulator(new WebAssembly.Instance(module, createWasmImportObject()), ir, backend, 14, plan);
      handle = initialize(sim, init);
      return;
    }
    // Resident machines fetch assets during boot. Their channel waits for
    // each reply before sending more commands. The Game Boy pipeline stays
    // synchronous so several checkpoint requests can be posted in advance.
    const response = handle(data);
    if (response instanceof Promise) {
      void response.then(publish).catch(error => {
        // Surface async failures to the owner's Worker.onerror as well.
        setTimeout(() => { throw error; });
      });
    } else publish(response);
  };
  globalThis.onmessageerror = () => { throw new Error('Invalid simulation worker input'); };
}
