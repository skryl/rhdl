// From web/ after build:prod, run bun run bench:gameboy:tabs [frames] [warmup] [trace order] [tab IDs...]
// Trace off is 0, on is 1. A short check across all views is bun run bench:gameboy:tabs 12 4 01.
import assert from 'node:assert/strict';
import { chromium, type Page } from 'playwright';
import { scenes } from '../app/components/gameboy/lib/checkpoints';
import type { GameBoySession } from '../app/components/gameboy/lib/session';
import type { AppState } from '../app/types/state';
import { createStaticServer, serverBaseUrl } from '../test/integration/browser_test_harness';
import { dotsPerFrame } from './gameboy_frame_metrics';

const [lengthArg = '180', warmupArg = '24', order = '0110', ...requested] = process.argv.slice(2);
const frames = Number(lengthArg);
const warmup = Number(warmupArg);
const views = ['ioTab', 'componentTab', 'vcdTab', 'componentGraphTab', 'memoryTab', 'editorTab'];
const tabs = requested.length ? requested : views;
assert(Number.isSafeInteger(frames) && frames >= 12 && Number.isSafeInteger(warmup) && warmup >= 4);
assert(['01', '0110', '01101001'].includes(order), 'Trace order must be 01, 0110 or 01101001');
assert(tabs.every(id => views.includes(id)) && new Set(tabs).size === tabs.length, 'Expected unique tab IDs');

type Panel = HTMLElement & { board: GameBoySession };
type BenchWindow = Window & { __RHDL_UX_STATE__: AppState; taskMs(): Promise<number> };

async function prepare(page: Page, tab: string, trace: boolean) {
  const panel = page.locator('rhdl-gameboy');
  await page.click('[data-tab="ioTab"]');
  await panel.locator('select').selectOption('level1');
  await page.click('#resetBtn');
  await panel.getByRole('button', { name: 'Resume', exact: true }).waitFor();
  if (await panel.evaluate(el => (el as Panel).board.sim.trace_enabled())) await page.click('#traceStopBtn');
  await page.click('#traceClearBtn');
  if (trace) await page.click('#traceStartBtn');
  await page.click(`[data-tab="${tab}"]`);
  await page.waitForSelector(`#${tab}.active`);
  if (tab === 'componentGraphTab') {
    await page.waitForSelector('#componentVisual canvas');
    await page.waitForFunction(() => document.querySelector('#componentGraphMeta')?.textContent?.includes('layout=elk'));
  } else if (tab === 'editorTab') {
    await page.waitForSelector('#editorVimCanvas');
    await page.waitForFunction(() => document.querySelector('#editorStatus')?.textContent === 'vim.wasm ready');
  }
}

async function measure(page: Page, tab: string, trace: boolean) {
  await prepare(page, tab, trace);
  const run = await page.locator('rhdl-gameboy').evaluate(async (element, options) => {
    const { board, shadowRoot } = element as Panel;
    const { sim } = board;
    const browser = window as unknown as BenchWindow;
    const frame = () => sim.runner_frame_count();
    const pc = () => sim.peek('debug_pc');
    if (!board.isDefault || !board.usesSchedule || sim.backend.id !== 'verilator' ||
        board.start !== 'level1' || frame() !== options.scene.frame || pc() !== options.scene.pc ||
        sim.trace_enabled() !== options.trace) throw new Error('Unexpected Level 1 reset or trace state');

    const ctx = shadowRoot!.querySelector('canvas')!.getContext('2d')!;
    const clock = board.runWorker;
    const read = sim.runner_framebuffer;
    const paint = ctx.putImageData;
    const submit = paint.bind(ctx);
    let seen = frame();
    let last = performance.now();
    async function nextFrame() {
      while (frame() === seen) {
        if (performance.now() - last > 30000) throw new Error('No Game Boy frame in 30 seconds');
        await new Promise(requestAnimationFrame);
      }
      seen++;
      if (frame() !== seen || !board.workerActive || board.usingFallback) {
        throw new Error('Nonconsecutive frame or inactive worker');
      }
      last = performance.now();
    }
    document.querySelector<HTMLButtonElement>('#runBtn')!.click();
    for (let i = 0; i < options.warmup; i++) await nextFrame();

    const start = frame();
    const startPc = pc();
    const signals = sim.trace_signal_count();
    const watches = browser.__RHDL_UX_STATE__.watchRows.length;
    const batch = document.querySelector<HTMLInputElement>('#runBatch')!.valueAsNumber;
    const uiEvery = document.querySelector<HTMLInputElement>('#uiUpdateCycles')!.valueAsNumber;
    const previous = sim.trace_change_count();
    let dots = 0, batches = 0, reads = 0, paints = 0, workerMs = 0;
    board.runWorker = (batch, now, accept) => clock.call(board, batch, now, sample => {
      dots += sample.result.cycles_run;
      batches++;
      workerMs += sample.ms;
      accept(sample);
    });
    sim.runner_framebuffer = reuse => {
      reads++;
      return read.call(sim, reuse);
    };
    ctx.putImageData = (image, x, y) => {
      paints++;
      if (frame() !== start + paints) throw new Error('Missing or repeated Game Boy paint');
      submit(image, x, y);
    };
    // Request CPU samples at both boundaries. Await CDP only after recording the last frame.
    const before = browser.taskMs();
    const begin = performance.now();
    try {
      for (let i = 0; i < options.frames; i++) await nextFrame();
    } finally {
      board.runWorker = clock;
      sim.runner_framebuffer = read;
      ctx.putImageData = paint;
    }
    const after = browser.taskMs();
    const work = { start, startPc, end: frame(), pc: pc(), signals, watches, batch, uiEvery, dots, batches };
    const changes = sim.trace_change_count() - previous;
    const tracing = sim.trace_enabled();
    const [firstMs, lastMs] = await Promise.all([before, after]);
    return { work, tracing, changes, reads, paints, elapsedMs: last - begin, workerMs, cpuMs: lastMs - firstMs };
  }, { frames, warmup, trace, scene: scenes.level1 });
  await page.click('#pauseBtn');
  return run;
}

type Run = Awaited<ReturnType<typeof measure>>;
function rates(runs: Run[]) {
  const sum = (key: 'elapsedMs' | 'cpuMs' | 'workerMs') => runs.reduce((n, r) => n + r[key], 0);
  const count = runs.length * frames;
  return { frames: count, fps: 1000 * count / sum('elapsedMs'),
    mainThreadMsPerFrame: sum('cpuMs') / count, workerClockMsPerFrame: sum('workerMs') / count };
}

let baseline: Run['work'] | undefined;
let traceChanges: number | undefined;
const server = await createStaticServer(import.meta.dir + '/..', { distOnly: true });
try {
  const browser = await chromium.launch({ headless: true });
  try {
    console.log(JSON.stringify({ chromium: browser.version(), frames, warmup, order, tabs }));
    for (const tab of tabs) {
      const page = await browser.newPage({ viewport: { width: 1440, height: 960 } });
      page.setDefaultTimeout(90000);
      const errors: string[] = [];
      page.on('pageerror', e => errors.push(e.message));
      const cdp = await page.context().newCDPSession(page);
      await cdp.send('Performance.enable', { timeDomain: 'threadTicks' });
      await page.exposeFunction('taskMs', async () => {
        const { metrics } = await cdp.send('Performance.getMetrics');
        const tasks = metrics.find(m => m.name === 'TaskDuration');
        assert(tasks, 'Chromium did not report renderer task time');
        return 1000 * tasks.value;
      });
      await page.goto(serverBaseUrl(server) + '/index.html?runner=gameboy', { waitUntil: 'domcontentloaded' });
      const panel = page.locator('rhdl-gameboy');
      await panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
      assert.equal(await panel.evaluate(el => (el as Panel).board.sim.trace_enabled()), false);

      const runs: Run[] = [];
      for (const mode of order) {
        const trace = mode === '1';
        const run = await measure(page, tab, trace);
        const { work } = run;
        assert.equal(work.start, scenes.level1.frame + warmup);
        assert.equal(work.end, work.start + frames);
        assert.equal(work.dots, frames * dotsPerFrame);
        assert(work.batch > 0 && work.uiEvery > 0 && work.signals > 0 && work.watches > 0);
        assert.equal(work.batches, frames * Math.ceil(dotsPerFrame / work.batch));
        baseline ??= work;
        assert.deepEqual(work, baseline, 'Hardware work differed between trials');
        assert.equal(run.tracing, trace);
        if (trace) {
          assert(run.changes > 0);
          traceChanges ??= run.changes;
        }
        assert.equal(run.changes, trace ? traceChanges : 0);
        assert.equal(run.paints, tab === 'ioTab' ? frames : 0);
        assert.equal(run.reads, run.paints);
        assert(run.cpuMs > 0 && run.elapsedMs > 0 && run.workerMs > 0);
        runs.push(run);
        console.log(JSON.stringify({ tab, trial: runs.length, ...run, ...rates([run]) }));
      }
      await page.close();
      assert.deepEqual(errors, []);
      for (const trace of [false, true]) {
        const group = runs.filter(r => r.tracing === trace);
        console.log(JSON.stringify({ tab, trace, runs: group.length, ...rates(group) }));
      }
    }
  } finally {
    await browser.close();
  }
} finally {
  server.close();
}
