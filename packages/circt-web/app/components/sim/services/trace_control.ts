import type { WasmIrSimulator } from '../runtime/wasm_ir_simulator';

export function initializeTraceCapture(sim: WasmIrSimulator, enabled: boolean) {
  sim.trace_clear();
  sim.trace_clear_signals();
  sim.trace_all_signals();
  sim.trace_set_timescale('1ns');
  sim.trace_set_module_name('rhdl_top');
  if (enabled) {
    sim.trace_start();
    sim.trace_capture();
  } else sim.trace_stop();
}
