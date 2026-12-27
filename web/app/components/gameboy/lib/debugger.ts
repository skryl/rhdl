import type { Breakpoint, Execution } from '../../sim/runtime/machine_protocol';
import { WorkerChannel } from '../../sim/runtime/worker_channel';
import type { WasmIrSimulator } from '../../sim/runtime/wasm_ir_simulator';
import type { ClockInit } from './clock';
import { restoreState } from './checkpoints';
import { gameBoySlice } from './controls';

export type DebugInit = Omit<ClockInit, 'state'> & { state?: Uint8Array };
export type DebugCommand =
  | { type: 'powerOn' }
  | { type: 'advance'; dots: number; joystick: number; breakpoints: Breakpoint[] };

export interface DebugReply {
  state: Uint8Array;
  execution?: Execution;
}

// The debugger accepts a single exact boundary at a time. It does not
// predict inputs, queue future frames or pace itself against the LCD.
export class GameBoyDebugger {
  private readonly channel: WorkerChannel<DebugInit, DebugCommand, DebugReply>;
  private revision: number;
  private limit = 128;
  private closed = false;

  constructor(
    private readonly sim: WasmIrSimulator, ir: string, init: DebugInit, failed: (error: Error) => void
  ) {
    this.revision = sim.revision;
    this.channel = new WorkerChannel('./assets/pkg/gameboy_worker.js',
      { instance: sim.instance, backend: sim.backend.id, ir }, init, failed);
  }

  async powerOn() {
    return (await this.channel.request({ type: 'powerOn' })).state;
  }

  get edited() { return this.revision !== this.sim.revision; }

  input(previous: number) {
    if (previous === this.revision) this.revision = this.sim.revision;
  }

  async advance(dots: number, breakpoints: Breakpoint[]) {
    const joystick = this.sim.peek('joystick');
    const start = performance.now();
    const command = {
      type: 'advance' as const, joystick, breakpoints,
      dots: breakpoints.length ? Math.min(dots, this.limit) : dots
    };
    const { state, execution } = await this.channel.request(command);
    if (this.closed || this.edited) return;
    if (!execution?.cycles_run) throw new Error('Game Boy debugger did not advance');
    if (breakpoints.length) this.limit = gameBoySlice(execution.cycles_run, performance.now() - start, dots);
    const physical = this.sim.peek('joystick');
    restoreState(this.sim, state);
    this.sim.captureTraceIfEnabled();
    if (physical !== joystick) this.sim.poke('joystick', physical);
    this.revision = this.sim.revision;
    return { ...execution, joystick };
  }

  destroy() {
    this.closed = true;
    this.channel.destroy();
  }
}
