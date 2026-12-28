import test from 'node:test';
import assert from 'node:assert/strict';

import { GENERATED_RUNNER_PRESETS } from '../../app/components/runner/config/generated_presets';
import { startBrowserTest } from './browser_test_harness';

const EXPECTED_RUNNERS = ['cpu', 'mos6502', 'apple2', 'gameboy', 'riscv', 'riscv_linux'];
const DEFAULT_MEMORY_LENGTH = 768;
const DEFAULT_TRACE_ENABLED_ON_LOAD = false;

type RunnerPreset = {
  preferredBackend?: string;
  io?: {
    memory?: {
      dumpLength?: number;
    };
  };
  defaults?: {
    traceEnabled?: boolean;
  };
  traceEnabledOnLoad?: boolean;
};

const presets: Record<string, RunnerPreset> = GENERATED_RUNNER_PRESETS;

test('runner presets select Verilator for Game Boy and compiler for the other systems', { timeout: 120000 }, async (t) => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const { browser, baseUrl } = session;

  const page = await browser.newPage();
  const pageErrors: string[] = [];
  const consoleErrors: string[] = [];

  page.on('pageerror', (err) => {
    const message = String(err?.message || err);
    pageErrors.push(message);
  });
  page.on('console', (msg) => {
    if (msg.type() !== 'error') {
      return;
    }
    const text = msg.text();
    if (text.includes('Failed to load resource: the server responded with a status of 404')) {
      return;
    }
    consoleErrors.push(text);
  });

  await page.goto(`${baseUrl}/index.html`, { waitUntil: 'domcontentloaded' });
  await page.waitForSelector('#runnerSelect', { timeout: 20000 });

  await page.waitForFunction((expected) => {
    const select = document.querySelector('#runnerSelect');
    if (!(select instanceof HTMLSelectElement)) {
      return false;
    }
    const available = new Set(Array.from(select.options).map((opt) => opt.value));
    return expected.every((id) => available.has(id));
  }, EXPECTED_RUNNERS, { timeout: 120000 });

  // The browser only receives the bundled app. Read the generated config in Bun.
  for (const runnerId of EXPECTED_RUNNERS) {
    const preset = presets[runnerId];
    const traceEnabled = Object.prototype.hasOwnProperty.call(preset || {}, 'traceEnabledOnLoad')
      ? preset?.traceEnabledOnLoad === true
      : preset?.defaults?.traceEnabled === true;
    assert.equal(preset?.preferredBackend, runnerId === 'gameboy' ? 'verilator' : 'compiler', `${runnerId} preferred backend`);
    assert.equal(preset?.io?.memory?.dumpLength, DEFAULT_MEMORY_LENGTH, `${runnerId} memory dump length`);
    assert.equal(traceEnabled, DEFAULT_TRACE_ENABLED_ON_LOAD, `${runnerId} trace enabled on load`);
  }

  assert.deepEqual(pageErrors, [], `Unhandled page errors: ${pageErrors.join(' | ')}`);
  assert.deepEqual(consoleErrors, [], `Console errors: ${consoleErrors.join(' | ')}`);
});
