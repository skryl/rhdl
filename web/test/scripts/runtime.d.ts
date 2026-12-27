import type { RuntimeContext } from '../../app/types/runtime';
import type { WasmIrSimulator } from '../../app/components/sim/runtime/wasm_ir_simulator';

declare global {
  interface Window {
    runtime?: RuntimeContext & { sim: WasmIrSimulator | null };
  }
}
