// Benchmarks the production UI in Chromium, including the actual WASM adapter.
// Run bundle exec rake 'bench:web[gameboy]' from the repository root.
import assert from 'node:assert/strict';
import { chromium, type Page } from 'playwright';
import { scenes } from '../app/components/gameboy/lib/checkpoints';
import type { GameBoySession } from '../app/components/gameboy/lib/session';
import { createStaticServer, serverBaseUrl } from '../test/integration/browser_test_harness';

const dotsPerFrame = 456 * 154;
const samples = Number(process.argv[2] || 3);
assert(Number.isSafeInteger(samples) && samples > 0, 'Pass a positive integer sample count');
const median = (rates: number[]) => {
  const sorted = [...rates].sort((a, b) => a - b);
  return (sorted[Math.floor((rates.length - 1) / 2)] + sorted[Math.floor(rates.length / 2)]) / 2;
};

async function measure(page: Page, backend: string) {
  const panel = page.locator('rhdl-gameboy');
  if (await page.inputValue('#backendSelect') !== backend) {
    await page.selectOption('#backendSelect', backend);
    await page.locator('#loadRunnerBtn:enabled').waitFor({ state: 'attached' });
  }
  await panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
  await panel.locator('select').selectOption('level1');
  await page.click('#resetBtn');
  await panel.getByRole('button', { name: 'Resume', exact: true }).waitFor();

  // Run six frames with a one-frame Down press to warm V8 and verify the
  // same Level 1 LCD used by web:verify. Keep hashing out of timed sections.
  const raw = await panel.evaluate(async (el, options) => {
    const { board } = el as unknown as { board: GameBoySession };
    const { sim, start } = board;
    if (start !== 'level1' || sim.backend.id !== options.backend) throw new Error('Wrong hardware or scene');
    const advance = (dots: number) => {
      for (let left = dots; left > 0; left -= 4096) {
        const count = Math.min(4096, left);
        if (sim.runner_run_cycles(count)?.cycles_run !== count) throw new Error('Short simulation run');
      }
    };
    const signature = async () => {
      const hash = await crypto.subtle.digest('SHA-256', new Uint8Array(sim.runner_framebuffer()));
      const lcd = Array.from(new Uint8Array(hash), n => n.toString(16).padStart(2, '0')).join('');
      return { pc: sim.peek('debug_pc'), frame: sim.runner_frame_count(), lcd };
    };
    const checks = [await signature()];
    sim.poke('joystick', 0xf7);
    advance(options.dotsPerFrame);
    const buttons = sim.runner_read_zpram(0x0b);
    sim.poke('joystick', 0xff);
    advance(5 * options.dotsPerFrame);
    checks.push(await signature());

    // Start both measurements at rest. Otherwise the timed hardware run
    // would exercise crouching while the live UI run had no button pressed.
    board.restart('level1');
    if (board.start !== 'level1') throw new Error('Level 1 restore failed');
    advance(6 * options.dotsPerFrame);
    checks.push(await signature());
    const rates = [];
    for (let i = 0; i < options.samples; i++) {
      const t = performance.now();
      advance(6 * options.dotsPerFrame);
      rates.push(6000 / (performance.now() - t));
      checks.push(await signature());
    }
    return { checks, rates, buttons };
  }, { samples, dotsPerFrame, backend });
  assert.equal(raw.checks[0].lcd, scenes.level1.lcd);
  assert.equal(raw.buttons, 0x80, 'Down was not sampled by the game');
  assert.equal(raw.checks[1].lcd, 'e4ddf0d1e3ff92176ab081339fefa749d2dcc1bc3be3db401c52d6d18f7ca3a6');
  for (const [index, { frame }] of raw.checks.slice(2).entries()) {
    assert.equal(frame, scenes.level1.frame + 6 * (index + 1), 'Expected six complete LCD frames per sample');
  }

  // Restart to discard the timed low-level steps. Use the real Run loop and
  // sample completed LCD frames while the UI renders, with no artificial cap.
  await page.click('#resetBtn');
  await panel.getByRole('button', { name: 'Resume', exact: true }).click();
  const ui = await panel.evaluate(async (el, count) => {
    const { board } = el as unknown as { board: GameBoySession };
    const { sim } = board;
    const rates = [];
    let time = performance.now();
    let frame = sim.runner_frame_count();
    for (let i = 0; i <= count; i++) {
      do {
        await new Promise(requestAnimationFrame);
        if (performance.now() - time > 120000) throw new Error('Game Boy stopped advancing');
      } while (sim.runner_frame_count() - frame < 6);
      if (!board.workerActive || board.usingFallback) throw new Error('Game Boy UI must clock in a worker');
      const now = performance.now();
      const current = sim.runner_frame_count();
      if (i > 0) rates.push(1000 * (current - frame) / (now - time));
      frame = current;
      time = now;
    }
    return rates;
  }, samples);
  await panel.getByRole('button', { name: 'Pause', exact: true }).click();
  const result = { backend, rawFps: median(raw.rates), uiFps: median(ui), raw: raw.rates, ui };
  console.log(JSON.stringify(result));
  return raw.checks;
}

const server = await createStaticServer(import.meta.dir + '/..', { distOnly: true });
try {
  const browser = await chromium.launch({ headless: true });
  try {
    console.log(`Chromium ${browser.version()}, Prince of Persia Level 1, ${samples} × 6 frames after warmup`);
    const page = await browser.newPage({ viewport: { width: 1440, height: 960 } });
    const errors: string[] = [];
    page.on('pageerror', error => errors.push(error.message));
    page.setDefaultTimeout(120000);
    await page.goto(serverBaseUrl(server) + '/index.html?runner=gameboy', { waitUntil: 'domcontentloaded' });
    await page.locator('rhdl-gameboy').getByRole('button', { name: 'Pause', exact: true }).waitFor();
    assert.equal(await page.inputValue('#backendSelect'), 'verilator');
    const reference = await measure(page, 'verilator');
    for (const backend of ['arcilator', 'compiler']) {
      assert.deepEqual(await measure(page, backend), reference, backend + ' PC, frame or LCD mismatch');
    }
    assert.deepEqual(errors, []);
    console.log(`All ${reference.length} PC, frame and LCD checkpoints match across the three backends.`);
  } finally {
    await browser.close();
  }
} finally {
  server.close();
}
