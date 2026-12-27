import test from 'node:test';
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
      pageMachines: 0, pageClocks: 0, modules: [] as string[], replies: 0, hold: false, advances: 0
    };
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
        this.addEventListener('message', () => probe.replies++);
      }
      const send = () => Reflect.apply(post, this, [message, ...args]);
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
  await page.waitForFunction(n => {
    const text = document.querySelector('#simStatus')?.textContent || '';
    return text.startsWith('Cycle ' + n + ' |') && text.includes('PAUSED');
  }, count);
}

test('Apple II initializes and clocks its WASM only in a simulation worker', { timeout: 120000 }, async t => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const page = await session.browser.newPage();
  const errors: string[] = [];
  page.on('pageerror', err => errors.push(err.message));
  await observeClocks(page);
  await page.goto(session.baseUrl + '/index.html', { waitUntil: 'domcontentloaded' });
  await waitForApple2Startup(page);
  await step(page, 127);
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

test('a blocked worker at startup reports the fallback and still supports stepping', { timeout: 120000 }, async t => {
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
  await waitForApple2Startup(page);
  await step(page, 37);
  assert.match(await page.innerText('#backendStatus'), /main thread fallback/);
  const probe = await page.evaluate(() => window.clockProbe);
  assert.equal(probe.pageMachines, 1);
  assert.ok(probe.pageClocks > 0);
});
