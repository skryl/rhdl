import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { counterIr } from '../fixtures/counter_ir';
import assert from 'node:assert/strict';
import type { Page } from 'playwright';
import { startBrowserTest, waitForApple2Startup } from './browser_test_harness';

interface ClockProbe {
  pageMachines: number;
  pageClocks: number;
  modules: string[];
  replies: number;
  hold: boolean;
  advances: number;
  reads: number;
  steps: string[];
  machines: string[];
}

declare global {
  interface Window {
    clockProbe: ClockProbe;
    releaseClock?: () => void;
    crashMachine: () => void;
  }
}

// Instrument only the main realm. A renderer or terminal worker cannot
// satisfy this test, nor can a worker that leaves the page clock running.
async function observeClocks(page: Page) {
  await page.addInitScript(() => {
    const probe = window.clockProbe = {
      pageMachines: 0, pageClocks: 0, modules: [] as string[], replies: 0, hold: false, advances: 0,
      reads: 0, steps: [] as string[], machines: [] as string[]
    };
    document.addEventListener('click', event => {
      if (event.target instanceof Element && event.target.closest('#stepBtn')) {
        probe.steps.push(document.querySelector<HTMLInputElement>('#stepTicks')?.value ?? '');
      }
    }, true);
    const descriptor = Object.getOwnPropertyDescriptor(WebAssembly.Instance.prototype, 'exports')!;
    Object.defineProperty(WebAssembly.Instance.prototype, 'exports', {
      ...descriptor,
      get() {
        const raw = descriptor.get!.call(this);
        if (!raw.sim_create) return raw;
        const wrapped = { ...raw };
        for (const name of ['sim_create', 'sim_exec', 'runner_run']) {
          if (!raw[name]) continue;
          wrapped[name] = (...args: number[]) => {
            if (name === 'sim_create') probe.pageMachines++;
            else if (name === 'runner_run' || [1, 2, 6].includes(args[1])) probe.pageClocks++;
            return raw[name](...args);
          };
        }
        return wrapped;
      }
    });
    const post = Worker.prototype.postMessage;
    Worker.prototype.postMessage = function(message: unknown, ...args: unknown[]) {
      const packet = message as { module?: unknown; backend?: string; command?: { type: string } };
      if (packet?.module instanceof WebAssembly.Module && packet.backend) {
        probe.modules.push(packet.backend);
        window.crashMachine = () => this.dispatchEvent(new ErrorEvent('error', {
          cancelable: true, message: 'injected worker failure'
        }));
        this.addEventListener('message', event => {
          probe.replies++;
          const metadata = event.data?.result?.metadata;
          if (metadata) probe.machines.push(metadata.runner);
        });
      }
      const send = () => Reflect.apply(post, this, [message, ...args]);
      if (packet?.command?.type === 'read') probe.reads++;
      if (packet?.command?.type === 'advance') {
        probe.advances++;
        if (probe.hold) {
          window.releaseClock = () => {
            probe.hold = false;
            delete window.releaseClock;
            send();
          };
          return;
        }
      }
      send();
    };
  });
}

async function step(page: Page, count: number) {
  await page.fill('#stepTicks', String(count));
  await page.click('#stepBtn');
  try {
    await page.waitForFunction(n => {
      const text = document.querySelector('#simStatus')?.textContent || '';
      return text.startsWith('Cycle ' + n + ' |') && text.includes('PAUSED');
    }, count);
  } catch (cause) {
    const state = await page.evaluate(() => ({
      probe: window.clockProbe,
      status: document.querySelector('#simStatus')?.textContent,
      runner: document.querySelector('#runnerStatus')?.textContent,
      log: document.querySelector('#eventLog')?.textContent?.slice(0, 500)
    })).catch(() => null);
    throw new Error(`Expected to pause at cycle ${count}. ${JSON.stringify(state)}`, { cause });
  }
}

test('Apple II initializes and clocks its WASM only in a simulation worker', { timeout: 120000 }, async t => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const page = await session.browser.newPage();
  const errors: string[] = [];
  page.on('pageerror', err => errors.push(err.message));
  await observeClocks(page);
  // Pause real loading after the controls exist, before startup can
  // finish registering their handlers.
  let release!: () => void;
  const held = new Promise<void>(resolve => { release = resolve; });
  await page.route('**/simulation_worker.js', async route => {
    await held;
    await route.continue();
  });
  const controls = page.locator('#terminalToggleBtn, #sidebarToggleBtn, .tab-btn, #runnerSelect, #backendSelect, #loadRunnerBtn');
  const request = page.waitForRequest('**/simulation_worker.js');
  try {
    await page.goto(session.baseUrl + '/index.html', { waitUntil: 'domcontentloaded' });
    await request;
    assert.ok(await page.locator('#terminalToggleBtn').isDisabled(), 'terminal toggle accepted an unhandled click');
    assert.ok(await controls.evaluateAll(elements => elements.every(element => element.matches(':disabled'))));
  } finally {
    release();
  }
  await waitForApple2Startup(page);
  assert.ok(await controls.evaluateAll(elements => elements.every(element => element.matches(':enabled'))));
  await step(page, 127);
  assert.equal(await page.evaluate(() => window.clockProbe.reads), 0, 'hidden memory view fetched data');
  await page.click('[data-tab="memoryTab"]');
  await page.waitForFunction(() => window.clockProbe.reads > 0);
  await page.click('[data-tab="ioTab"]');
  assert.match(await page.innerText('#backendStatus'), /worker/);
  await page.evaluate(() => {
    window.clockProbe.hold = true;
    document.querySelector<HTMLInputElement>('#runBatch')!.value = '113';
    document.querySelector<HTMLElement>('#runBtn')!.click();
  });
  await page.waitForFunction(() => !!window.releaseClock);
  await page.click('#pauseBtn');
  // Give the display multiple chances to react while the worker is blocked.
  await page.evaluate(() => new Promise<void>(done =>
    requestAnimationFrame(() => requestAnimationFrame(() => done()))));
  assert.match(await page.innerText('#simStatus'), /^Cycle 127 .*PAUSED/);
  await page.evaluate(() => window.releaseClock!());
  await page.waitForFunction(() => /^Cycle 240 .*PAUSED/.test(document.querySelector('#simStatus')!.textContent!));
  await page.click('#resetBtn');
  await page.waitForFunction(() => /^Cycle 0 .*PAUSED/.test(document.querySelector('#simStatus')!.textContent!));

  // Reset supersedes the remaining chunks of a long step.
  await page.evaluate(() => { window.clockProbe.hold = true; });
  await page.fill('#stepTicks', '15000');
  await page.click('#stepBtn');
  await page.waitForFunction(() => !!window.releaseClock);
  await page.click('#resetBtn');
  await page.evaluate(() => window.releaseClock!());
  await page.waitForSelector('#stepBtn:enabled');
  await step(page, 13);
  const probe = await page.evaluate(() => window.clockProbe);
  assert.equal(probe.advances, 4, JSON.stringify(probe));
  assert.equal(probe.pageClocks, 0, JSON.stringify(probe));
  assert.equal(probe.pageMachines, 0, JSON.stringify(probe));
  assert.deepEqual(probe.modules, ['compiler']);
  assert.ok(probe.replies >= 2);
  await page.evaluate(() => window.crashMachine());
  await page.click('#runBtn');
  assert.match(await page.innerText('#simStatus'), /worker stopped.*Reload.*injected/);
  await page.click('#loadRunnerBtn');
  await page.waitForFunction(() => window.clockProbe.modules.length === 2);
  await waitForApple2Startup(page);
  await step(page, 71);

  await page.evaluate(() => { window.clockProbe.hold = true; });
  await page.click('#runBtn');
  await page.waitForFunction(() => !!window.releaseClock);
  await page.selectOption('#runnerSelect', 'cpu');
  await page.click('#loadRunnerBtn');
  await page.waitForFunction(() => window.clockProbe.modules.length === 3 &&
    !!document.querySelector('#loadRunnerBtn:enabled') &&
    document.querySelector('#runnerStatus')?.textContent?.includes('CPU (examples/8bit/hdl/cpu)'));
  await page.evaluate(() => window.releaseClock!());
  await step(page, 23);
  assert.equal(await page.evaluate(() => window.clockProbe.pageClocks), 0);
  assert.deepEqual(errors, []);
});

test('a packaged simulator rejects a blocked worker before clocking the page', { timeout: 120000 }, async t => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const page = await session.browser.newPage();
  await observeClocks(page);
  await page.addInitScript(() => {
    window.Worker = class extends Worker {
      constructor(url: string | URL, options?: WorkerOptions) {
        if (String(url).includes('simulation_worker.js')) throw new Error('blocked by test');
        super(url, options);
      }
    };
  });
  await page.goto(session.baseUrl + '/index.html', { waitUntil: 'domcontentloaded' });
  await page.waitForFunction(() => document.querySelector('#eventLog')?.textContent?.includes('blocked by test'));
  assert.doesNotMatch(await page.innerText('#backendStatus'), /main thread fallback/);
  const probe = await page.evaluate(() => window.clockProbe);
  assert.equal(probe.pageMachines, 0);
  assert.equal(probe.pageClocks, 0);
});

test('manual IR breaks on the first matching edge and exports that trace from the worker', { timeout: 120000 }, async t => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const page = await session.browser.newPage();
  await observeClocks(page);
  await page.goto(session.baseUrl + '/index.html', { waitUntil: 'domcontentloaded' });
  await waitForApple2Startup(page);
  await page.selectOption('#runnerSelect', 'generic');
  assert.equal(await page.inputValue('#backendSelect'), 'interpreter');
  assert.deepEqual(await page.locator('#backendSelect option:enabled').evaluateAll(
    options => options.map(node => (node as HTMLOptionElement).value)
  ), ['interpreter']);
  await page.fill('#irJson', counterIr);
  await page.click('#loadRunnerBtn');
  await page.waitForFunction(() => window.clockProbe.modules.length === 2 &&
    !!document.querySelector('#loadRunnerBtn:enabled') &&
    document.querySelector('#runnerStatus')?.textContent?.includes('Generic IR Runner'));
  await page.click('#traceStartBtn');
  await page.waitForFunction(() => document.querySelector('#traceStatus')?.textContent?.includes('Trace enabled'));
  await page.fill('#bpSignal', 'q');
  await page.fill('#bpValue', '3');
  await page.click('#addBpBtn');
  await page.fill('#runBatch', '100');
  await page.click('#runBtn');
  await page.waitForFunction(() => /^Cycle 3 .*PAUSED/.test(document.querySelector('#simStatus')!.textContent!));
  assert.match(await page.innerText('#eventLog'), /Breakpoint hit at cycle 3: q=/);
  const download = page.waitForEvent('download');
  await page.click('#downloadVcdBtn');
  const vcd = await readFile(await (await download).path(), 'utf8');
  const q = vcd.match(/\$var\s+\w+\s+8\s+(\S+)\s+q\b/);
  assert.ok(q, vcd.slice(0, 600));
  const values = vcd.split('\n').filter(row => row.startsWith('b') && row.trim().endsWith(' ' + q[1]));
  assert.match(values.at(-1) || '', /^b0*11\s/);
  const probe = await page.evaluate(() => window.clockProbe);
  assert.deepEqual(probe.modules, ['compiler', 'interpreter']);
  assert.equal(probe.pageClocks, 0);
});

test('all supported resident presets use their own backend in a worker', { timeout: 360000 }, async t => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const page = await session.browser.newPage();
  const errors: string[] = [];
  page.on('pageerror', err => errors.push(err.message));
  await observeClocks(page);
  await page.goto(session.baseUrl + '/index.html', { waitUntil: 'domcontentloaded' });
  await waitForApple2Startup(page);
  const machines: Record<string, string> = {
    apple2: 'apple2', cpu: 'cpu8bit', mos6502: 'mos6502', riscv: 'riscv', riscv_linux: 'riscv'
  };
  let loaded = 1;
  for (const [runner, kind] of Object.entries(machines)) {
    await page.selectOption('#runnerSelect', runner);
    const expected = ['interpreter', 'compiler'];
    if (kind === 'apple2' || kind === 'riscv') expected.push('arcilator', 'verilator');
    assert.deepEqual(await page.locator('#backendSelect option:enabled').evaluateAll(
      options => options.map(node => (node as HTMLOptionElement).value)
    ), expected, runner);
    for (const backend of expected) {
      // Changing the backend also loads the selected design.
      if (await page.inputValue('#backendSelect') === backend) await page.click('#loadRunnerBtn');
      else await page.selectOption('#backendSelect', backend);
      await page.waitForFunction(() => !!document.querySelector('#loadRunnerBtn:enabled'), null, { timeout: 90000 });
      const label = runner + ' / ' + backend;
      assert.match(await page.innerText('#backendStatus'), /worker/, label);
      await step(page, 19);
      const probe = await page.evaluate(() => window.clockProbe);
      assert.equal(probe.machines.length, ++loaded, label);
      assert.equal(probe.modules.at(-1), backend, label);
      assert.equal(probe.machines.at(-1), kind, label);
      assert.equal(probe.pageMachines + probe.pageClocks, 0, label);
      assert.deepEqual(errors, [], label);
    }
  }
});

test('Game Boy resets, steps and checks breakpoints in workers on every backend', { timeout: 240000 }, async t => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const page = await session.browser.newPage();
  const errors: string[] = [];
  page.on('pageerror', err => errors.push(err.message));
  await observeClocks(page);
  await page.goto(session.baseUrl + '/index.html?runner=gameboy', { waitUntil: 'domcontentloaded' });
  const panel = page.locator('rhdl-gameboy');
  for (const backend of ['verilator', 'compiler', 'arcilator', 'interpreter']) {
    if (backend !== 'verilator') await page.selectOption('#backendSelect', backend);
    await page.waitForSelector('#loadRunnerBtn:enabled');
    await panel.getByRole('button', { name: 'Pause', exact: true }).waitFor();
    await page.click('#resetBtn');
    await panel.getByRole('button', { name: 'Resume' }).waitFor();
    const base = await page.evaluate(() => {
      const text = document.querySelector('#simStatus')!.textContent!;
      return Number(text.match(/^Cycle (\d+)/)![1]);
    });
    const dots = backend === 'interpreter' ? 3 : 513;
    await page.fill('#stepTicks', String(dots));
    await page.click('#stepBtn');
    await page.waitForFunction(n => document.querySelector('#simStatus')?.textContent?.startsWith('Cycle ' + n + ' |'), base + dots);
    await page.click('[data-tab="vcdTab"]');
    await page.fill('#bpSignal', 'joystick');
    await page.fill('#bpValue', '255');
    await page.click('#addBpBtn');
    await page.click('#runBtn');
    await page.waitForFunction(n => {
      const text = document.querySelector('#simStatus')?.textContent || '';
      return text.startsWith('Cycle ' + n + ' |') && text.includes('PAUSED');
    }, base + dots + 1);
    assert.match(await page.innerText('#eventLog'), /Breakpoint hit at cycle \d+: joystick=/);
    const probe = await page.evaluate(() => window.clockProbe);
    assert.equal(probe.pageClocks, 0, backend + ' ' + JSON.stringify(probe));
    assert.ok(probe.modules.includes(backend));
    assert.deepEqual(errors, [], backend);
    await page.click('[data-tab="ioTab"]');
    if (backend === 'verilator') {
      await page.evaluate(() => { window.clockProbe.hold = true; });
      await page.fill('#stepTicks', '125000');
      await page.click('#stepBtn');
      await page.waitForFunction(() => !!window.releaseClock);
      await page.click('#resetBtn');
      await page.evaluate(() => window.releaseClock!());
      await page.waitForSelector('#stepBtn:enabled');
      assert.ok((await page.innerText('#simStatus')).startsWith('Cycle ' + base + ' |'));
      assert.equal(await page.evaluate(() => window.clockProbe.pageClocks), 0);
    }
  }
});
