// From web/, after a production build, run bun run bench:gameboy:live.
// Positional arguments are frame periods, warmup periods, target FPS (or native) and backend.
// RHDL_GAMEBOY_IDLE_TRACE=1 adds an after-run log of idle callbacks and the next LCD frame due.
import assert from 'node:assert/strict';
import { cpus, loadavg } from 'node:os';
import { chromium, type Locator } from 'playwright';
import { scenes } from '../app/components/gameboy/lib/checkpoints';
import { paintGameBoyLcd } from '../app/components/gameboy/lib/lcd';
import type { GameBoySession } from '../app/components/gameboy/lib/session';
import { createStaticServer, serverBaseUrl } from '../test/integration/browser_test_harness';
import { dotsPerFrame, frameMetrics, nativeTiming, refreshMetrics, type HardwareFrame, type IdleCallback } from './gameboy_frame_metrics';

const frames = Number(process.argv[2] ?? 180);
const warmup = Number(process.argv[3] ?? 24);
const native = process.argv[4] === 'native';
const target = native ? 4194304 / dotsPerFrame : Number(process.argv[4] ?? 30);
const backend = process.argv[5] ?? 'verilator';
const reference = backend === 'verilator' ? 'arcilator' : 'verilator';
assert(Number.isInteger(frames) && frames >= 12);
if (native) assert(frames >= 600, 'Native cadence verification needs at least 600 frame periods');
assert(Number.isInteger(warmup) && warmup >= 1);
assert(Number.isFinite(target) && target >= 0);
assert(['verilator', 'arcilator', 'compiler'].includes(backend));

interface Submission extends HardwareFrame {
  pc: number;
  buttons: number;
  runMs: number;
  clockAt: number;
  lcd: string;
}

type Panel = HTMLElement & { board: GameBoySession };

async function measure(panel: Locator) {
  const palette = new Uint8ClampedArray(16);
  paintGameBoyLcd(Uint8Array.of(0, 1, 2, 3), palette);
  return panel.evaluate(async (element, options) => {
    const { board, shadowRoot } = element as Panel;
    const sim = board.sim;
    const tracingAtStart = sim.trace_enabled();
    const initialChanges = sim.trace_change_count();
    const canvas = shadowRoot!.querySelector('canvas')!;
    const toggle = shadowRoot!.querySelector<HTMLButtonElement>('.toggle')!;
    const ctx = canvas.getContext('2d')!;
    const run = sim.runner_run_cycles.bind(sim);
    const poll = board.runWorker.bind(board);
    const paint = ctx.putImageData.bind(ctx);
    const shots: Submission[] = [];
    const inputs: { dots: number, value: number, at: number }[] = [];
    const turnsAt: number[] = [];
    const pixels: Uint8ClampedArray[] = [];
    const initial = sim.runner_frame_count();
    let dots = 0;
    let runMs = 0;
    let workerDots = 0;
    let clockAt = 0;
    let start = -1;

    // Observe actual completed batches. Full timers and breakpoints stay enabled.
    sim.runner_run_cycles = (...args) => {
      const value = sim.peek('joystick');
      if (value !== inputs.at(-1)?.value) inputs.push({ dots, value, at: performance.now() });
      const begin = performance.now();
      const result = run(...args);
      clockAt = performance.now();
      runMs += clockAt - begin;
      if (!result?.cycles_run) throw new Error('Hardware stopped advancing');
      dots += result.cycles_run;
      return result;
    };
    // Count fresh hardware samples only when the page accepts them. The
    // worker reports physical input levels at the start of each WASM call.
    let polledAt = 0;
    board.runWorker = (batch, now, consume) => {
      polledAt = performance.now();
      return poll(batch, now, sample => {
        const value = sample.joystick;
        if (value !== inputs.at(-1)?.value) {
          inputs.push({ dots, value, at: sample.at - performance.timeOrigin });
        }
        clockAt = sample.at - performance.timeOrigin + sample.ms;
        runMs += sample.ms;
        dots += sample.result.cycles_run;
        workerDots += sample.result.cycles_run;
        consume(sample);
      });
    };
    ctx.putImageData = (image, x, y) => {
      paint(image, x, y);
      const frame = sim.runner_frame_count();
      if (frame < initial + options.warmup) return;
      shots.push({ frame, dots, runMs, clockAt, pc: sim.peek('debug_pc'), buttons: sim.runner_read_zpram(11), observedAt: null, lcd: '' });
      if (x || y || image.width !== 160 || image.height !== 144) throw new Error('Unexpected partial canvas paint');
      // Record the RGBA bytes actually submitted to the context. Reading back
      // the GPU texture here forces synchronous rasterization on every frame.
      pixels.push(image.data.slice());
    };

    // Use the panel's ordinary keyboard events. The reference replays the pin
    // transitions actually seen by the board, including simulated tap holds.
    let direction = '';
    function press(code: string) {
      const key = (type: string) => canvas.dispatchEvent(new KeyboardEvent(type,
        { code: direction, key: direction, bubbles: true, composed: true, cancelable: true }));
      if (direction) key('keyup');
      direction = code;
      if (direction) key('keydown');
    }
    canvas.focus();
    press('ArrowRight');
    toggle.click();
    let turns = 0;
    let idleCallbacks = 0;
    const refreshes: { at: number, polledAt: number }[] = [];
    let active = performance.now();
    let seen = initial;
    try {
      for (;;) {
        await new Promise(requestAnimationFrame);
        const now = performance.now();
        if (now - active > 120000) throw new Error('No new Game Boy image in 120 seconds');
        const latest = shots.at(-1);
        if (latest) refreshes.push({ at: now, polledAt });
        if (!latest || latest.frame <= seen) {
          if (start >= 0) idleCallbacks++;
          continue;
        }
        latest.observedAt = now;
        seen = latest.frame;
        active = now;
        if (start < 0) start = shots.length - 1;
        const elapsed = seen - shots[start].frame;
        if (elapsed >= options.frames) {
          const actual = ctx.getImageData(0, 0, 160, 144).data;
          const expected = pixels.at(-1)!;
          if (!actual.every((v, i) => v === expected[i])) throw new Error('Canvas differs from submitted frame');
          break;
        }
        if (turns < 2 && elapsed >= (turns + 1) * options.frames / 3) {
          turnsAt.push(performance.now());
          press(turns === 0 ? 'ArrowDown' : 'ArrowRight');
          turns++;
        }
      }
    } finally {
      sim.runner_run_cycles = run;
      board.runWorker = poll;
      ctx.putImageData = paint;
      press('');
      toggle.click();
    }

    const signalTracing = { start: tracingAtStart, end: sim.trace_enabled(),
      changes: sim.trace_change_count() - initialChanges };
    // No hashing, canvas conversion or replay in the timed path.
    const colors = new Uint32Array(Uint8Array.from(options.rgba).buffer);
    for (const [i, sample] of shots.entries()) {
      const raw = new Uint8Array(160 * 144);
      const rgba = new Uint32Array(pixels[i].buffer);
      for (let p = 0; p < raw.length; p++) {
        const index = colors.indexOf(rgba[p]);
        if (index < 0) throw new Error('Bad LCD color at pixel ' + p);
        raw[p] = index;
      }
      const bytes = new Uint8Array(await crypto.subtle.digest('SHA-256', raw));
      sample.lcd = Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
    }
    // Input latency starts at the synthetic browser key event. FF8B is
    // sampled at VBlank, so it gives a conservative guest response time.
    const latency = turnsAt.map((at, i) => {
      const first = inputs.find(input => input.at >= at && input.value === (i ? 254 : 247));
      const guest = shots.find(shot => first && shot.dots > first.dots &&
        shot.buttons === (i ? 0x10 : 0x80) && shot.observedAt !== null);
      if (!first || !guest) throw new Error('Missing timed joypad response ' + i);
      return { toClockMs: first.at - at, toGuestFrameMs: guest.observedAt! - at };
    });
    return { shots: shots.slice(start), refreshes, idleCallbacks, workerDots, inputs: inputs.map(({ dots, value }) => ({ dots, value })), initial, latency, signalTracing };
  }, { frames, warmup, rgba: Array.from(palette) });
}

// Replay the same controls and dose of hardware work on a new board. Stop at
// the exact presentation dots so comparisons also catch partial scanout.
async function replay(panel: Locator, data: Awaited<ReturnType<typeof measure>>, plain: boolean) {
  return panel.evaluate(async (element, { inputs, shots, plain }) => {
    const { board } = element as Panel;
    if (board.canSchedule) board.setSchedule(!plain);
    if (plain && !board.canSchedule) throw new Error('Missing plain Verilator replay');
    board.restart('level1');
    const sim = board.sim;
    let dots = 0;
    let event = 0;
    let ms = 0;
    const output = [];
    const advance = (target: number) => {
      while (dots < target) {
        const n = Math.min(target - dots, 16384);
        if (sim.runner_run_cycles(n)?.cycles_run !== n) throw new Error('Short hardware run');
        dots += n;
      }
    };
    for (const sample of shots) {
      const start = performance.now();
      while (event < inputs.length && inputs[event].dots < sample.dots) {
        advance(inputs[event].dots);
        sim.poke('joystick', inputs[event++].value);
      }
      advance(sample.dots);
      if (sample !== shots[0]) ms += performance.now() - start;
      const bytes = new Uint8Array(await crypto.subtle.digest('SHA-256', new Uint8Array(sim.runner_framebuffer())));
      output.push({
        frame: sim.runner_frame_count(), pc: sim.peek('debug_pc'), buttons: sim.runner_read_zpram(11),
        lcd: Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('')
      });
    }
    return { output, ms };
  }, { ...data, plain });
}

const server = await createStaticServer(import.meta.dir + '/..', { distOnly: true });
try {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 960 } });
    const errors: string[] = [];
    page.on('pageerror', error => errors.push(error.message));
    page.setDefaultTimeout(120000);
    await page.goto(serverBaseUrl(server) + '/index.html?runner=gameboy', { waitUntil: 'domcontentloaded' });
    const panel = page.locator('rhdl-gameboy');
    const waitRunning = () => panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
    async function prepare(id: string) {
      if (await page.inputValue('#backendSelect') !== id) {
        await page.selectOption('#backendSelect', id);
        await page.locator('#loadRunnerBtn:enabled').waitFor({ state: 'attached' });
        await waitRunning();
      }
      await panel.locator('select').selectOption('level1');
      await page.click('#resetBtn');
      await panel.getByRole('button', { name: 'Resume', exact: true }).waitFor();
      assert.equal(await panel.evaluate(el => (el as Panel).board.sim.backend.id), id);
    }

    console.log(JSON.stringify({ chromium: browser.version(), cpu: cpus()[0].model, load: loadavg(), backend, frames, warmup, target }));
    await waitRunning();
    await prepare(backend);
    const data = await measure(panel);
    const stats = frameMetrics(data.shots);
    const simulatedMs = data.shots.at(-1)!.runMs - data.shots[0].runMs;
    const clockSpanMs = data.shots.at(-1)!.clockAt - data.shots[0].clockAt;
    const timing = nativeTiming(stats);
    const idle: IdleCallback[] | undefined = process.env.RHDL_GAMEBOY_IDLE_TRACE === '1' ? [] : undefined;
    const display = refreshMetrics(data.shots, data.refreshes, idle);
    console.log(JSON.stringify({ stats, timing, simulatedMs, clockSpanMs, idleCallbacks: data.idleCallbacks,
      workerDots: data.workerDots, inputs: data.inputs, latency: data.latency, display, signalTracing: data.signalTracing }));
    if (idle) console.log(JSON.stringify({ idle }));
    assert.deepEqual(data.signalTracing, { start: false, end: false, changes: 0 },
      'Live playback expects signal tracing off. Use bench:gameboy:tabs to measure tracing.');
    assert.equal(display.waitingForClock + display.afterClock, data.idleCallbacks);
    assert.equal(data.initial, scenes.level1.frame);
    assert.deepEqual(data.inputs.filter(x => x.value !== 255).map(x => x.value), [254, 247, 254]);
    assert(data.shots.some(s => s.buttons === 0x10), 'Guest did not read Right');
    assert(data.shots.some(s => s.buttons === 0x80), 'Guest did not read Down');
    assert(new Set(data.shots.map(s => s.lcd)).size > 1, 'LCD stayed static throughout movement');

    let measuredRawFps = 0;
    const checks = backend === 'verilator' ? [backend, 'verilator-plain', reference] : [backend, reference];
    for (const id of checks) {
      if (id === reference) await prepare(id);
      const { output, ms } = await replay(panel, data, id === 'verilator-plain');
      for (const [index, { frame, pc, buttons, lcd }] of data.shots.entries()) {
        assert.deepEqual(output[index], { frame, pc, buttons, lcd }, id + ' mismatch at frame ' + frame);
      }
      const directFps = stats.dots * 1000 / dotsPerFrame / ms;
      console.log(JSON.stringify({ backend: id, directFps, verified: output.length }));
      if (id === backend) measuredRawFps = directFps;
    }
    assert.deepEqual(errors, []);
    assert.equal(data.workerDots, data.shots.at(-1)!.dots, 'Clock did not run entirely in the worker');
    if (target > 0) {
      assert.equal(stats.missing, 0, 'Hardware frames missing at presentation');
      assert.equal(stats.repeated, 0, 'Repeated presentation of a hardware frame');
      if (backend !== 'compiler') assert.equal(stats.dots, stats.completed * dotsPerFrame, 'Partial scanout');
      if (native) {
        assert(measuredRawFps >= 60, 'Insufficient direct simulation headroom');
        assert(timing.onTime, 'Playback drift exceeds one native LCD refresh');
      } else {
        assert(stats.observedFps >= target && stats.modelFps >= target, 'Sustained FPS target missed');
      }
    }
  } finally {
    await browser.close();
  }
} finally {
  server.close();
}
