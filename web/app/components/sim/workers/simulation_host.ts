import { createWasmImportObject } from '../controllers/runtime_controller';
import type { WorkerInit } from '../runtime/simulation_worker';
import { WasmIrSimulator } from '../runtime/wasm_ir_simulator';

type Handler<Command, Result> = (command: Command) => { output: Result; transfer?: Transferable[] };

// Set up one independent instance of exactly the module loaded in this tab.
// Commands are processed sequentially. An uncaught exception is delivered
// to the owning SimulationWorker, which terminates this worker on failure.
export function installSimulationWorker<Init, Command, Result>(
  initialize: (sim: WasmIrSimulator, init: Init) => Handler<Command, Result>
) {
  let handle: Handler<Command, Result> | undefined;
  globalThis.onmessage = ({ data }: MessageEvent) => {
    if (!handle) {
      const { module, ir, backend, init } = data as WorkerInit<Init>;
      const sim = new WasmIrSimulator(new WebAssembly.Instance(module, createWasmImportObject()), ir, backend);
      handle = initialize(sim, init);
      return;
    }
    const { output, transfer = [] } = handle(data);
    globalThis.postMessage(output, { transfer });
  };
  globalThis.onmessageerror = () => { throw new Error('Invalid simulation worker input'); };
}
