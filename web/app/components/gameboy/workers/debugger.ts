import type { WasmIrSimulator } from '../../sim/runtime/wasm_ir_simulator';
import type { Execution } from '../../sim/runtime/machine_protocol';
import type { DebugCommand, DebugReply } from '../lib/debugger';
import { captureState } from '../lib/checkpoints';

export function debugGameBoy(sim: WasmIrSimulator, command: DebugCommand): DebugReply {
  if (command.type === 'powerOn') return { state: captureState(sim) };
  const { joystick, dots, breakpoints } = command;
  sim.poke('joystick', joystick);
  const stops = breakpoints.map(bp => ({ ...bp, index: sim.get_signal_idx(bp.name) }));
  const execution: Execution = {
    cycles_run: 0, speaker_toggles: 0, key_cleared: false, text_dirty: false
  };
  while (execution.cycles_run < dots) {
    // A step spans VBlank when requested. A breakpoint needs to see
    // every intermediate dot, even during a large configured run batch.
    const count = stops.length ? 1 : dots - execution.cycles_run;
    const result = sim.runner_run_cycles(count, 0, false);
    if (!result?.cycles_run) throw new Error('Game Boy debugger failed to advance');
    execution.cycles_run += result.cycles_run;
    execution.speaker_toggles += result.speaker_toggles;
    execution.text_dirty ||= !!result.text_dirty;
    for (const { name, index, value } of stops) {
      const current = index < 0 ? sim.peek(name) : sim.peek_by_idx(index);
      if (BigInt(current) === value) {
        execution.hit = { signal: name, value };
        return { state: captureState(sim), execution };
      }
    }
  }
  return { state: captureState(sim), execution };
}
