import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { LiveVcdParser } from '../../app/components/sim/runtime/live_vcd_parser';
import { createHash } from 'node:crypto';
import test from 'node:test';
import type { GameBoySession } from '../../app/components/gameboy/lib/session';
import type { Locator, Page } from 'playwright';
import { scenes } from '../../app/components/gameboy/lib/checkpoints';
import { startBrowserTest, waitForApple2Startup } from './browser_test_harness';

async function loadGameBoy(page: Page, baseUrl: string, direct = false) {
  page.setDefaultTimeout(60000);
  const query = direct ? '?runner=gameboy' : '';
  await page.goto(`${baseUrl}/index.html${query}`, { waitUntil: 'domcontentloaded' });
  if (!direct) {
    await waitForApple2Startup(page);
    await page.selectOption('#runnerSelect', 'gameboy');
    await page.click('#loadRunnerBtn');
  }
  const panel = page.locator('rhdl-gameboy');
  await panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
  assert.match(await page.innerText('#simStatus'), /RUNNING/);
  assert.equal(await page.inputValue('#backendSelect'), 'verilator');
  return panel;
}

async function readJoystick(page: Page) {
  // Step once to sample the actual pin in Runner Debug without moving focus.
  await page.evaluate(() => document.querySelector<HTMLButtonElement>('#stepBtn')!.click());
  await page.waitForSelector('#stepBtn:enabled');
  const row = page.locator('#apple2DebugBody tr').filter({ hasText: 'joystick' });
  return Number.parseInt(await row.locator('td').last().innerText(), 16);
}

async function lcdHash(page: Page) {
  const shades = await page.locator('rhdl-gameboy canvas').evaluate(canvas => {
    if (!(canvas instanceof HTMLCanvasElement) || canvas.width !== 160 || canvas.height !== 144) {
      throw new Error('Missing Game Boy LCD');
    }
    const { data } = canvas.getContext('2d')!.getImageData(0, 0, 160, 144);
    // Map the four displayed colors back to the circuit's two-bit shades.
    const green = [237, 188, 111, 48];
    return Array.from({ length: 160 * 144 }, (_, i) => green.indexOf(data[4 * i + 1]));
  });
  assert.ok(shades.every(value => value >= 0));
  return createHash('sha256').update(Uint8Array.from(shades)).digest('hex');
}

test('Game Boy drives its active-low pins, cold boots a local cartridge and releases inputs on exit',
  { timeout: 240000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage({ hasTouch: true });
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));

    // Invalid fast-start data must still leave the hardware usable.
    await page.route('**/pop.verilator.checkpoints', route => route.fulfill({ body: 'invalid state' }));
    const panel = await loadGameBoy(page, session.baseUrl, true);
    const button = (name: string) => panel.getByRole('button', { name, exact: true });
    await button('Pause').click();
    assert.equal(await panel.locator('select').inputValue(), 'boot');
    assert.match(await page.innerText('#eventLog'), /checkpoint rejected/i);
    await page.click('#resetBtn');
    await panel.locator('canvas').focus();
    await page.keyboard.down('ArrowRight');
    await page.keyboard.down('z');
    await page.keyboard.down('Enter');
    assert.equal(await readJoystick(page), 0x6e);
    await page.keyboard.up('Enter');
    assert.equal(await readJoystick(page), 0xee);
    await page.evaluate(() => window.dispatchEvent(new Event('blur')));
    assert.equal(await readJoystick(page), 0xff);
    await page.keyboard.up('ArrowRight');
    await page.keyboard.up('z');

    await page.locator('#stepTicks').focus();
    await page.keyboard.down('x');
    assert.equal(await readJoystick(page), 0xff);
    await page.keyboard.up('x');

    const b = button('B');
    await b.hover();
    await page.mouse.down();
    assert.equal(await readJoystick(page), 0xdf);
    await page.mouse.move(1, 1);
    await page.mouse.up();
    assert.equal(await readJoystick(page), 0xff);
    await button('Resume').click();
    assert.match(await page.innerText('#simStatus'), /RUNNING/);

    const picker = panel.locator('input[type=file]');
    await picker.setInputFiles({ name: 'bad.gb', mimeType: 'application/octet-stream', buffer: Buffer.alloc(1) });
    await panel.getByRole('alert').waitFor();
    assert.equal(await panel.locator('h2').innerText(), 'Prince of Persia');
    await picker.setInputFiles({ name: 'local.gb', mimeType: 'application/octet-stream', buffer: Buffer.alloc(32768) });
    await panel.getByRole('heading', { name: 'local.gb' }).waitFor();
    assert.equal(await panel.locator('select').isDisabled(), true);
    await button('Prince of Persia').click();
    assert.equal(await panel.locator('h2').innerText(), 'Prince of Persia');
    assert.equal(await panel.getByRole('alert').count(), 0);

    await page.setViewportSize({ width: 390, height: 844 });
    await panel.scrollIntoViewIfNeeded();
    const rect = await panel.boundingBox();
    assert.ok(rect && rect.width <= 390 && rect.x >= 0 && rect.x + rect.width <= 390);
    await button('Start').tap();
    await page.selectOption('#runnerSelect', 'cpu');
    await page.click('#loadRunnerBtn');
    await panel.waitFor({ state: 'hidden' });
    await page.locator('#apple2TextScreen').waitFor({ state: 'visible' });
    assert.deepEqual(errors, []);
  });

test('Game Boy automatically runs Prince of Persia and renders each restored hardware LCD',
  { timeout: 240000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage();
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));
    const panel = await loadGameBoy(page, session.baseUrl);
    assert.equal(await panel.locator('h2').innerText(), 'Prince of Persia');
    assert.equal(await panel.locator('select').inputValue(), 'menu');
    assert.equal(await page.locator('#apple2TextScreen').isVisible(), false);

    for (const id of ['menu', 'level1', 'title'] as const) {
      if (id !== 'menu') await panel.locator('select').selectOption(id);
      await page.click('#resetBtn');
      await panel.getByRole('button', { name: 'Resume' }).waitFor();
      assert.equal(await lcdHash(page), scenes[id].lcd, id);
      const pc = page.locator('#apple2DebugBody tr').filter({ hasText: 'debug_pc' });
      assert.equal(Number.parseInt(await pc.locator('td').last().innerText(), 16), scenes[id].pc);
    }

    const scheduled = panel.getByRole('checkbox', { name: 'Scheduled Verilator' });
    assert.equal(await scheduled.count(), 1);
    assert(await scheduled.isChecked());
    await scheduled.uncheck();
    assert.equal(await lcdHash(page), scenes.title.lcd, 'changing schedule must preserve the current board');
    assert.equal(await scheduled.isChecked(), false);
    // Hold Start for one full hardware frame. The game must change its LCD
    // after the next frame, matching the independent gameplay replay.
    await page.fill('#stepTicks', String(456 * 154));
    await panel.locator('canvas').focus();
    await page.keyboard.down('Enter');
    await page.evaluate(() => document.querySelector<HTMLButtonElement>('#stepBtn')!.click());
    await panel.getByText(`Frame ${scenes.title.frame + 1}`, { exact: true }).waitFor({ timeout: 120000 });
    await page.keyboard.up('Enter');
    await scheduled.check();
    await page.click('#stepBtn');
    await panel.getByText(`Frame ${scenes.title.frame + 2}`, { exact: true }).waitFor({ timeout: 120000 });
    assert.equal(await lcdHash(page), '23236359e79a1622a96bf445e6dfee299b7fc8556b242a59700e3bba28ef0678');
    assert.deepEqual(errors, []);
  });


type Panel = HTMLElement & { board: GameBoySession };

async function checkSteppedState(page: Page, panel: Locator, dots: number) {
  await page.fill('#stepTicks', String(dots));
  await page.click('#stepBtn');
  await page.waitForSelector('#stepBtn:enabled');
  return panel.evaluate((element, count) => {
    const { board } = element as Panel;
    const { sim } = board;
    const snapshot = () => sim.runnerMemRead(11, 0, 262144);
    const stepped = snapshot();
    board.restart();
    const result = sim.runner_run_cycles(count);
    const direct = snapshot();
    return result?.cycles_run === count && stepped.length > 23040 && stepped.length === direct.length &&
      stepped.every((value, i) => direct[i] === value);
  }, dots);
}

async function checkWorkerSession(panel: Locator) {
  return panel.evaluate(async element => {
    const { board, shadowRoot } = element as Panel;
    const { sim } = board;
    const toggle = shadowRoot!.querySelector<HTMLButtonElement>('.toggle')!;
    const canvas = shadowRoot!.querySelector('canvas')!;
    const polls = board.runWorker.bind(board);
    const samples: { dots: number; joystick: number }[] = [];
    board.runWorker = (batch, now, consume) => polls(batch, now, sample => {
      samples.push({ dots: sample.result.cycles_run, joystick: sample.joystick });
      consume(sample);
    });
    const snapshot = () => sim.runnerMemRead(11, 0, 262144);
    const unchanged = (saved: Uint8Array) => {
      const current = snapshot();
      return saved.length === current.length && saved.every((v, i) => current[i] === v);
    };
    canvas.focus();
    canvas.dispatchEvent(new KeyboardEvent('keydown',
      { code: 'ArrowRight', key: 'ArrowRight', bubbles: true, composed: true }));
    toggle.click();
    const start = performance.now();
    while (samples.length < 3) {
      await new Promise(requestAnimationFrame);
      if (performance.now() - start > 30000) throw new Error('No live worker batches arrived');
    }
    const usedWorker = board.workerActive;
    toggle.click();
    const paused = snapshot();
    for (let i = 0; i < 3; i++) await new Promise(requestAnimationFrame);
    const frozen = !board.workerActive && unchanged(paused);
    board.runWorker = polls;
    // Compare all registers, pins, mapper bytes, memories and the LCD against
    // the same backend executing the same real clock batches directly.
    board.restart();
    for (const { joystick, dots } of samples) {
      sim.poke('joystick', joystick);
      if (sim.runner_run_cycles(dots, 0, false, true)?.cycles_run !== dots) {
        throw new Error('Inline comparison stopped early');
      }
    }
    sim.poke('joystick', 0xff);
    return {
      usedWorker, frozen, input: samples[0].joystick,
      matchingState: paused.length > 23040 && unchanged(paused)
    };
  });
}

test('Switching Game Boy backends restores matching hardware and accepts the joypad',
  { timeout: 240000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage();
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));
    const panel = await loadGameBoy(page, session.baseUrl, true);
    for (const backend of ['arcilator', 'compiler', 'interpreter', 'verilator']) {
      await page.selectOption('#backendSelect', backend);
      await page.locator('#loadRunnerBtn:enabled').waitFor({ state: 'attached' });
      await panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
      assert.equal((await page.textContent('#backendStatus'))?.split(' (')[0].trim(), `Backend: ${backend}`);
      assert.equal(await panel.locator('select').inputValue(), backend === 'interpreter' ? 'boot' : 'menu');
      assert.equal(await panel.getByRole('checkbox', { name: 'Scheduled Verilator' }).count(),
        backend === 'verilator' ? 1 : 0);
      await page.click('#resetBtn');
      await panel.getByRole('button', { name: 'Resume' }).waitFor();
      if (backend !== 'interpreter') assert.equal(await lcdHash(page), scenes.menu.lcd, backend);
      // Exercise several transferred fragments on compiled engines.
      assert.ok(await checkSteppedState(page, panel, backend === 'interpreter' ? 7 : 8357), backend);
      await page.click('#resetBtn');
      assert.deepEqual(await checkWorkerSession(panel), {
        usedWorker: true, frozen: true, input: 0xfe, matchingState: true
      }, backend);
      await page.click('#resetBtn');
      await panel.locator('canvas').focus();
      await page.keyboard.down('ArrowDown');
      assert.equal(await readJoystick(page), 0xf7, backend);
      await page.keyboard.up('ArrowDown');
      assert.equal(await readJoystick(page), 0xff, backend);
    }
    assert.deepEqual(errors, []);
  });

test('the Game Boy worker keeps clocking with the LCD and debugger hidden on Components and Signals',
  { timeout: 120000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage();
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));
    const panel = await loadGameBoy(page, session.baseUrl, true);
    const result = await panel.evaluate(async el => {
      const { board, shadowRoot } = el as Panel;
      const { sim } = board;
      const ctx = shadowRoot!.querySelector('canvas')!.getContext('2d')!;
      const debug = document.getElementById('apple2DebugBody')!;
      const calls: Record<string, number> = {};
      function count(target: object, name: string) {
        const original = Reflect.get(target, name);
        Reflect.set(target, name, function(this: object, ...args: unknown[]) {
          calls[name] = (calls[name] || 0) + 1;
          return Reflect.apply(original, this, args);
        });
      }
      count(sim, 'runner_framebuffer');
      count(ctx, 'putImageData');
      count(debug, 'setData');
      count(debug, 'render');

      async function visit(id: string) {
        for (const key of Object.keys(calls)) calls[key] = 0;
        document.querySelector<HTMLButtonElement>(`[data-tab="${id}"]`)!.click();
        if (!document.getElementById(id)!.classList.contains('active')) throw new Error('Inactive ' + id);
        const first = sim.runner_frame_count();
        while (sim.runner_frame_count() < first + 3) {
          await new Promise(requestAnimationFrame);
          if (!board.workerActive) throw new Error('Worker stopped on ' + id);
        }
        return { ...calls };
      }
      const initial = await visit('ioTab');
      const components = await visit('componentTab');
      const signals = await visit('vcdTab');
      const returned = await visit('ioTab');
      const rgba = new DataView(ctx.getImageData(0, 0, 160, 144).data.buffer);
      const colors = [0xddeda7ff, 0x99bc70ff, 0x486f53ff, 0x16302eff];
      const pixels = sim.runner_framebuffer();
      const matching = pixels.length === 160 * 144 &&
        pixels.every((shade, i) => rgba.getUint32(4 * i) === colors[shade]);
      const rows = Array.from(debug.shadowRoot!.querySelectorAll<HTMLTableRowElement>('tbody tr'));
      const pc = rows.find(row => row.cells[0].textContent === 'debug_pc')!.cells[1].textContent;
      return {
        initial, components, signals, returned, matching,
        label: shadowRoot!.querySelector('.frame')!.textContent, frame: sim.runner_frame_count(),
        displayedPc: Number(pc), pc: sim.peek('debug_pc')
      };
    });
    for (const name of ['runner_framebuffer', 'putImageData', 'setData', 'render']) {
      assert.ok(result.initial[name] > 0 && result.returned[name] > 0, 'I/O must call ' + name);
      assert.equal(result.components[name], 0, 'Components called hidden ' + name);
      assert.equal(result.signals[name], 0, 'Signals called hidden ' + name);
    }
    assert.ok(result.matching, 'Returned LCD must match the current hardware image');
    assert.equal(result.label, 'Frame ' + result.frame.toLocaleString('en-US'));
    assert.equal(result.displayedPc, result.pc);
    assert.deepEqual(errors, []);
  });

test('a hidden tab, debugger edit and worker failure preserve the published Game Boy state',
  { timeout: 180000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage({ serviceWorkers: 'block' });
    const errors: string[] = [];
    page.on('pageerror', err => errors.push(err.message));
    // GitHub Pages and LAN environments can serve without isolation headers.
    await page.route('**/index.html?runner=gameboy', async route => {
      const response = await route.fetch();
      const headers = response.headers();
      delete headers['cross-origin-opener-policy'];
      delete headers['cross-origin-embedder-policy'];
      await route.fulfill({ response, headers });
    });
    await page.addInitScript(() => {
      const Original = Worker;
      globalThis.Worker = class extends Original {
        constructor(entry: string | URL, options?: WorkerOptions) {
          super(entry, options);
          if (String(entry).endsWith('gameboy_worker.js')) Reflect.set(window, 'clockWorker', this);
        }
      };
    });
    const panel = await loadGameBoy(page, session.baseUrl, true);
    const result = await panel.evaluate(async element => {
      const { board, shadowRoot } = element as Panel;
      const sim = board.sim;
      const wait = async (condition: () => boolean) => {
        const start = performance.now();
        while (!condition()) {
          await new Promise(requestAnimationFrame);
          if (performance.now() - start > 30000) throw new Error('Game Boy failed to advance');
        }
      };
      const frame = () => sim.runner_frame_count();
      const next = (last = frame()) => wait(() => frame() > last);
      const snapshot = () => sim.runnerMemRead(11, 0, 262144);
      const unchanged = (state: Uint8Array) => {
        const current = snapshot();
        return state.every((v, i) => current[i] === v);
      };
      await next();
      const canvas = shadowRoot!.querySelector('canvas')!;
      canvas.dispatchEvent(new KeyboardEvent('keydown',
        { code: 'ArrowRight', key: 'ArrowRight', bubbles: true, composed: true }));
      const live = board.workerActive && sim.peek('joystick') === 0xfe;
      let hidden = true;
      Object.defineProperty(document, 'hidden', { get: () => hidden });
      document.dispatchEvent(new Event('visibilitychange'));
      const stopped = !board.workerActive && sim.peek('joystick') === 0xff;
      const saved = snapshot();
      for (let n = 0; n < 3; n++) await new Promise(requestAnimationFrame);
      const frozen = unchanged(saved);
      hidden = false;
      document.dispatchEvent(new Event('visibilitychange'));
      await next();
      const resumed = board.workerActive;
      sim.poke('is_sgb', 1);
      await next();
      const edited = sim.peek('is_sgb') === 1 && board.workerActive;
      sim.poke('is_sgb', 0);
      await next();
      const before = snapshot();
      const worker = Reflect.get(window, 'clockWorker') as Worker;
      worker.dispatchEvent(new MessageEvent('messageerror'));
      const retained = unchanged(before);
      await next();
      return { isolated: crossOriginIsolated, live, stopped, frozen, resumed, edited, retained, fallback: !board.workerActive };
    });
    assert.deepEqual(result, {
      isolated: false, live: true, stopped: true, frozen: true, resumed: true,
      edited: true, retained: true, fallback: true
    });
    assert.match(await page.innerText('#eventLog'), /continuing on the main thread/i);
    assert.deepEqual(errors, []);
  });

test('a Start tap between worker frames reaches the guest and releases on the simulated clock',
  { timeout: 120000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage();
    const panel = await loadGameBoy(page, session.baseUrl, true);
    await panel.locator('select').selectOption('title');
    await page.click('#resetBtn');
    await panel.getByRole('button', { name: 'Resume', exact: true }).waitFor();
    const result = await panel.evaluate(async el => {
      const { board, shadowRoot } = el as Panel;
      const canvas = shadowRoot!.querySelector('canvas')!;
      const toggle = shadowRoot!.querySelector<HTMLButtonElement>('.toggle')!;
      const original = board.runWorker.bind(board);
      let idle = 0;
      let pressed = 0;
      let released = false;
      let guest = false;
      board.runWorker = (batch, now, consume) => original(batch, now, sample => {
        const dots = sample.result.cycles_run;
        if (sample.joystick === 0x7f) pressed += dots;
        else if (pressed) released = true;
        else idle += dots;
        if (board.sim.runner_read_zpram(11) === 8) guest = true;
        consume(sample);
      });
      canvas.focus();
      toggle.click();
      const start = performance.now();
      const wait = async (done: () => boolean) => {
        while (!done()) {
          await new Promise(requestAnimationFrame);
          if (performance.now() - start > 30000) throw new Error('Game Boy worker tap timed out');
        }
      };
      await wait(() => idle > 0);
      const readouts = [shadowRoot!.querySelector('.frame')!, document.getElementById('simStatus')!];
      const initial = readouts.map(label => ({ node: label.firstChild, text: label.textContent }));
      for (const type of ['keydown', 'keyup']) {
        canvas.dispatchEvent(new KeyboardEvent(type, {
          code: 'Enter', key: 'Enter', bubbles: true, composed: true, cancelable: true
        }));
      }
      await wait(() => released);
      const pin = board.sim.peek('joystick');
      const updates = readouts.map((label, index) => ({
        changed: label.textContent !== initial[index].text,
        reused: label.firstChild === initial[index].node
      }));
      toggle.click();
      return { pressed, guest, pin, updates };
    });
    const minimum = 2 * 70224 + 456;
    assert(result.pressed >= minimum && result.pressed < minimum + 20000);
    assert(result.guest);
    assert.equal(result.pin, 0xff);
    for (const update of result.updates) {
      assert(update.changed, 'Live counters should keep advancing');
      assert(update.reused, 'Counter updates should preserve the existing text node');
    }
  });

test('the Game Boy pin trace includes only published worker batches and downloads as VCD',
  { timeout: 120000 }, async t => {
    const session = await startBrowserTest(t);
    if (!session) return;
    const page = await session.browser.newPage();
    const panel = await loadGameBoy(page, session.baseUrl, true);
    await page.click('#pauseBtn');
    await page.click('#traceStartBtn');
    assert.match(await page.innerText('#traceStatus'), /Trace enabled/);
    const delivered = await panel.evaluate(async el => {
      const { board, shadowRoot } = el as Panel;
      const canvas = shadowRoot!.querySelector('canvas')!;
      const toggle = shadowRoot!.querySelector<HTMLButtonElement>('.toggle')!;
      const original = board.runWorker.bind(board);
      const pins: number[] = [];
      board.runWorker = (batch, now, consume) => original(batch, now, sample => {
        pins.push(sample.joystick);
        consume(sample);
      });
      const initial = board.sim.runner_frame_count();
      canvas.focus();
      toggle.click();
      const start = performance.now();
      let pressed = false;
      while (board.sim.runner_frame_count() < initial + 9) {
        await new Promise(requestAnimationFrame);
        if (performance.now() - start > 30000) throw new Error('No live frames while tracing');
        if (!pressed && pins.length > 0) {
          pressed = true;
          for (const type of ['keydown', 'keyup']) {
            canvas.dispatchEvent(new KeyboardEvent(type, {
              code: 'ArrowRight', key: 'ArrowRight', bubbles: true, composed: true, cancelable: true
            }));
          }
        }
      }
      toggle.click();
      return pins;
    });
    assert.ok(delivered.length > 0, 'tracing must keep the worker clock running');
    assert.ok(delivered.includes(0xfe));
    assert.equal(delivered.at(-1), 0xff);
    assert.match(await page.innerText('#traceStatus'), /batch/);
    await page.click('#traceStopBtn');
    const pending = page.waitForEvent('download');
    await page.click('#downloadVcdBtn');
    const file = await pending;
    const parser = new LiveVcdParser();
    parser.ingest(await readFile(await file.path(), 'utf8'));
    // Start captures the initial pins at t=0. Every subsequent sample must
    // correspond to the joystick level the worker actually clocked.
    assert.equal(parser.latestTime(), delivered.length);
    const pins = [0xff, ...delivered];
    assert.deepEqual(parser.series('joystick'),
      pins.map((v, t) => ({ t, v })).filter(({ t, v }) => !t || pins[t - 1] !== v));
    await page.click('#traceClearBtn');
    assert.match(await page.innerText('#traceStatus'), /Trace disabled.*changes 0/);
  });
