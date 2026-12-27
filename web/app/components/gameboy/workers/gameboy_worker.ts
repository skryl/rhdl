import { installSimulationWorker } from '../../sim/workers/simulation_host';
import { initializeGameBoy } from '../lib/board';
import { captureState, restoreState } from '../lib/checkpoints';
import type { ClockInit, ClockRequest, ClockTransfer } from '../lib/clock';

installSimulationWorker<ClockInit, ClockRequest, ClockTransfer[]>((sim, init) => {
  initializeGameBoy(sim, init.boot, init.cartridge);
  if (sim.backend.id === 'verilator' && !sim.runner_set_gameboy_schedule(init.scheduled)) {
    throw new Error('Selected Verilator schedule is unavailable');
  }
  restoreState(sim, init.state);

  return slices => {
    const output: ClockTransfer[] = [];
    const transfer: Transferable[] = [];
    for (const { dots, joystick, reuse } of slices) {
      const started = performance.now();
      sim.poke('joystick', joystick);
      const result = sim.runner_run_cycles(dots, 0, false, true);
      const ms = performance.now() - started;
      if (!result?.cycles_run) throw new Error('Game Boy clock failed to advance');
      const state = captureState(sim, reuse);
      output.push({ state, joystick, result, ms, at: started + performance.timeOrigin });
      transfer.push(state.buffer);
      if (result.frames_completed || result.cycles_run < dots) break;
    }
    return { output, transfer };
  };
});
