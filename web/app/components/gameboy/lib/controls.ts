const KEYS: Record<string, number> = {
  ArrowRight: 1,
  ArrowLeft: 2,
  ArrowUp: 4,
  ArrowDown: 8,
  KeyA: 16,
  KeyZ: 16,
  KeyS: 32,
  KeyX: 32,
  Backspace: 64,
  ShiftLeft: 64,
  ShiftRight: 64,
  Enter: 128,
  NumpadEnter: 128
};

const NAMES: Record<string, string> = {
  right: 'ArrowRight', left: 'ArrowLeft', up: 'ArrowUp', down: 'ArrowDown',
  a: 'KeyA', z: 'KeyZ', b: 'KeyX', x: 'KeyX', s: 'KeyS',
  select: 'Backspace', shift: 'ShiftLeft', backspace: 'Backspace', enter: 'Enter', start: 'Enter'
};

export function buttonForName(name: string): number {
  return buttonForKey(NAMES[name.toLowerCase()]);
}

export function buttonForKey(code: string): number {
  return KEYS[code] ?? 0;
}

// The title can wait two frames plus part of a scanline between joypad
// polls. Count board dots so throttled tabs and different CPUs behave alike.
const MIN_TAP_DOTS = 456 * (154 * 2 + 1);
const OPPOSITE: Record<number, number> = { 1: 2, 2: 1, 4: 8, 8: 4 };

// Multiple fingers and the keyboard can hold the same switch. During continuous
// execution a physical tap may be shorter than the game's interval between
// reads of FF00. Extend only those taps, in simulated time, through the next poll.
export class GameBoyPad {
  private readonly sources = new Map<string, number>();
  private readonly remaining = new Map<number, number>();
  private driven = 0;
  held = 0;

  constructor(private readonly drive: (mask: number) => void) {}

  down(source: string, bit: number) {
    if (!bit || this.sources.has(source)) return;
    this.sources.set(source, bit);
    const opposite = OPPOSITE[bit];
    if (opposite && !(this.held & opposite)) this.remaining.delete(opposite);
    if (!(this.held & bit)) this.remaining.set(bit, MIN_TAP_DOTS);
    this.held |= bit;
    this.update();
  }

  up(source: string, running: boolean) {
    const bit = this.sources.get(source);
    if (bit == null) return;
    this.sources.delete(source);
    if ([...this.sources.values()].includes(bit)) return;
    this.held &= ~bit;
    if (!running) this.remaining.delete(bit);
    this.update();
  }

  advance(dots: number, sampled = this.driven) {
    if (!this.remaining.size) return;
    for (const [bit, left] of this.remaining) {
      if (!(sampled & bit)) continue;
      if (dots >= left) this.remaining.delete(bit);
      else this.remaining.set(bit, left - dots);
    }
    this.update();
  }

  get extending() { return this.driven !== this.held; }

  // Do not count stale queued inputs against a new tap. Predict a short
  // tap's release using only clocks the worker has actually completed.
  predict(joystick: number, queued: { joystick: number, result: { cycles_run: number } }[], offset = 0) {
    if (joystick !== (this.driven ^ 255)) return joystick;
    let mask = this.held;
    for (const [bit, left] of this.remaining) {
      let remaining = left - offset;
      for (const sample of queued) {
        if (!(sample.joystick & bit)) remaining -= sample.result.cycles_run;
      }
      if (remaining > 0) mask |= bit;
    }
    return mask ^ 255;
  }

  clear() {
    this.sources.clear();
    this.remaining.clear();
    this.held = 0;
    this.update();
  }

  private update() {
    let mask = this.held;
    for (const bit of this.remaining.keys()) mask |= bit;
    if (mask !== this.driven) {
      this.drive(mask);
      this.driven = mask;
    }
  }
}

// Estimate a 12 ms slice from the last call. Limit growth while the WASM
// optimizer warms up and never exceed the batch requested in Simulation.
export function gameBoySlice(lastDots: number, elapsedMs: number, limit: number) {
  const next = Math.floor(lastDots * 12 / Math.max(1, elapsedMs));
  return Math.max(1, Math.min(limit, next, lastDots * 2));
}
