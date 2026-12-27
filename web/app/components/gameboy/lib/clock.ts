import { SimulationWorker } from '../../sim/runtime/simulation_worker';
import type { WasmIrSimulator } from '../../sim/runtime/wasm_ir_simulator';
import { restoreState } from './checkpoints';
import { gameBoySlice, type GameBoyPad } from './controls';

export interface ClockInit {
  boot: Uint8Array;
  cartridge: Uint8Array;
  state: Uint8Array;
  scheduled: boolean;
}

interface ClockSlice {
  reuse?: Uint8Array;
  joystick: number;
  dots: number;
}

export type ClockRequest = ClockSlice[];

export type ClockTransfer = ClockSample & { state: Uint8Array };

export interface ClockSample {
  joystick: number;
  at: number;
  ms: number;
  result: NonNullable<ReturnType<WasmIrSimulator['runner_run_cycles']>>;
}

const frameDots = 456 * 154;
const dotsPerMs = 4194304 / 1000;

function clocksWholeFrames(scheduled: boolean, batch: number) {
  return scheduled && batch >= 4096;
}

// Fast boards can reach VBlank inside a display refresh. Keep every
// configured simulation boundary and tap transition, without blocking
// between batches on the browser's message queue. Slower engines advance
// in adaptive slices so input and debugger edits remain responsive.
export function prepareClockSlices(
  scheduled: boolean, batch: number, slice: number, joystickAt: (offset: number) => number
): ClockRequest {
  const budget = clocksWholeFrames(scheduled, batch) ? frameDots : Math.min(batch, slice);
  const clocks = [];
  for (let at = 0; at < budget; at += batch) {
    clocks.push({ dots: Math.min(batch, budget - at), joystick: joystickAt(at) });
  }
  return clocks;
}

// Pace by real board dots. Keep fractional phase through 60 Hz (or faster)
// displays. Do not accumulate catch-up debt during long stalls.
export class GameBoyPacer {
  private deadline?: number;
  constructor(private readonly initialPackets = 1) {}

  waiting(now: number) {
    // If no packet is ready, bound credit to one frame. Otherwise a slow
    // worker startup could push the board above native speed for seconds.
    if (this.deadline !== undefined) {
      this.deadline = Math.max(this.deadline, now - frameDots / dotsPerMs);
    }
  }

  take(now: number, dots: number, ready = 1) {
    // Start the display clock with one spare frame on fast hardware.
    // This absorbs a late first batch without waiting again each frame.
    if (this.deadline === undefined && ready < this.initialPackets) return false;
    const duration = dots / dotsPerMs;
    const next = this.deadline === undefined ? now : this.deadline + duration;
    if (next > now) return false;
    // Keep the absolute DMG phase through up to three missed display
    // callbacks. A 60 Hz screen has three spare refreshes across 600
    // DMG frames. Longer stalls rebase with half a frame of credit so the
    // next refresh can present, without building a long catch-up queue.
    const period = frameDots / dotsPerMs;
    this.deadline = now - next > 4 * period ? now - period / 2 : next;
    return true;
  }
}

// Keep at most three frame periods outstanding, including worker calls.
// Every response is a coherent hardware boundary, including the LCD and
// debugger signals. Worker writes never mutate the foreground instance.
// Discarding this queue immediately pauses at the last published dot.
export class GameBoyClock {
  private readonly worker: SimulationWorker<ClockInit, ClockRequest, ClockTransfer[]>;
  private readonly queued: ClockTransfer[][] = [];
  private readonly pacer: GameBoyPacer;
  private readonly buffers: Uint8Array[] = [];
  private pending = 0;
  private readonly scheduled: boolean;
  private slice = 128;
  private closed = false;
  private revision: number;

  constructor(
    private readonly sim: WasmIrSimulator, private readonly pad: GameBoyPad, ir: string,
    init: ClockInit, readonly batch: number, failed: (error: Error) => void
  ) {
    this.revision = sim.revision;
    this.scheduled = init.scheduled;
    this.pacer = new GameBoyPacer(clocksWholeFrames(this.scheduled, this.batch) ? 2 : 1);
    this.worker = new SimulationWorker(
      './assets/pkg/gameboy_worker.js', { instance: sim.instance, backend: sim.backend.id, ir },
      init, sample => this.receive(sample), failed
    );
  }

  private request(delivering: ClockTransfer[] = []) {
    // Let the worker start the following frame before the page paints.
    // A simulated tap can expire partway through a batch. Until the exact
    // clock count is known, avoid predicting past an early VBlank.
    // A third frame absorbs a late worker wake-up. Slow engines stay
    // within two shorter slices for responsive input.
    const limit = clocksWholeFrames(this.scheduled, this.batch) ? 3 : 2;
    while (!this.closed && this.pending + this.queued.length < limit) {
      if (this.pending && this.pad.extending) break;
      const joystick = this.sim.peek('joystick');
      const queued = delivering.concat(...this.queued);
      const slices = prepareClockSlices(this.scheduled, this.batch, this.slice,
        at => this.pad.predict(joystick, queued, at));
      // Recycle each consumed state by transferring ownership back to
      // the worker. The foreground model has its own copy after restore.
      const transfer: Transferable[] = [];
      for (const slice of slices) {
        const buffer = this.buffers.pop();
        if (!buffer) break;
        slice.reuse = buffer;
        transfer.push(buffer.buffer);
      }
      this.pending++;
      this.worker.post(slices, transfer);
    }
  }

  private receive(samples: ClockTransfer[]) {
    this.pending--;
    const last = samples[samples.length - 1];
    if (!last.result.frames_completed) {
      this.slice = gameBoySlice(last.result.cycles_run, last.ms, this.batch);
    }
    this.queued.push(samples);
    this.request();
  }

  // A physical button drives the debugger pin immediately. The worker
  // samples it in the next request, without erasing unrelated edits.
  input(previous: number) {
    if (this.revision === previous) this.revision = this.sim.revision;
  }

  get edited() { return this.revision !== this.sim.revision; }

  poll(now: number, publish: (sample: ClockSample) => void) {
    if (!this.queued.length) this.pacer.waiting(now);
    while (!this.closed && this.queued.length) {
      const samples = this.queued[0];
      const dots = samples.reduce((total, sample) => total + sample.result.cycles_run, 0);
      if (!this.pacer.take(now, dots, this.queued.length)) break;
      this.queued.shift();
      this.request(samples);
      if (this.closed) return;
      for (const sample of samples) {
        const joystick = this.sim.peek('joystick');
        restoreState(this.sim, sample.state);
        // Capture only accepted checkpoints, before presenting any newer
        // physical button state at the debugger input.
        this.sim.captureTraceIfEnabled();
        this.buffers.push(sample.state);
        if (joystick !== sample.joystick) this.sim.poke('joystick', joystick);
        this.revision = this.sim.revision;
        publish(sample);
        // Never replace an unpainted VBlank with another frame.
        if (sample.result.frames_completed || this.edited || this.closed) return;
      }
    }
    this.request();
  }

  destroy() {
    this.closed = true;
    this.worker.destroy();
  }
}
