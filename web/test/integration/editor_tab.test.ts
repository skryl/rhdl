import test from 'node:test';
import assert from 'node:assert/strict';
import type { Page } from 'playwright';

import { startBrowserTest } from './browser_test_harness';

type TerminalTextElement = Element & {
  dataset?: DOMStringMap;
  value?: string;
};

async function runEditorTerminalCommand(page: Page, command: string, expectedMarker: string, timeoutMs = 60000): Promise<void> {
  await page.click('#editorTerminalOutput');
  await page.keyboard.type(command);
  await page.keyboard.press('Enter');

  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    const text = await page.$eval(
      '#editorTerminalOutput',
      (el) => {
        const terminalEl = el as TerminalTextElement;
        return String(terminalEl.dataset?.terminalText ?? terminalEl.value ?? terminalEl.textContent ?? '');
      }
    );
    if (text.includes(expectedMarker)) {
      return;
    }
    if (text.toLowerCase().includes('error:')) {
      throw new Error(`Editor terminal command failed for "${command}":\n${text.slice(0, 800)}`);
    }
    await page.waitForTimeout(200);
  }

  const tail = await page.$eval(
    '#editorTerminalOutput',
    (el) => {
      const terminalEl = el as TerminalTextElement;
      return String(terminalEl.dataset?.terminalText ?? terminalEl.value ?? terminalEl.textContent ?? '').slice(-1200);
    }
  );
  throw new Error(`Timed out waiting for marker "${expectedMarker}" after "${command}".\nTail:\n${tail}`);
}

test('editor tab executes code in mirb and refreshes IO trace view', { timeout: 240000 }, async (t) => {
  const session = await startBrowserTest(t, { assets: 'mirb' });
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
    if (msg.type() === 'error') {
      const text = msg.text();
      if (text.includes('Failed to load resource: the server responded with a status of 404')) {
        return;
      }
      consoleErrors.push(text);
    }
  });

  await page.goto(`${baseUrl}/index.html`, { waitUntil: 'domcontentloaded' });
  await page.waitForSelector('#simStatus', { timeout: 20000 });

  await page.click('#loadRunnerBtn');
  await page.waitForFunction(() => {
    const text = document.querySelector('#simStatus')?.textContent || '';
    return text.includes('Cycle 0');
  }, null, { timeout: 120000 });

  // The editor should not initialize Vim on a zero-sized hidden surface.
  assert.equal(await page.locator('#editorVimCanvas').isVisible(), false);
  assert.doesNotMatch(await page.innerText('#editorStatus'), /vim\.wasm ready/);
  // Initialize Vim with a multiline buffer larger than mirb's console,
  // including UTF-8 and a Ruby interpolation that needs the editor binding.
  await page.locator('#editorFallback').evaluate((field: HTMLTextAreaElement, source: string) => {
    field.value = source;
  }, ('# ' + 'π'.repeat(25) + '\n').repeat(200) + 'width = 8\n"bits=#{width}"');
  await page.click('[data-tab="editorTab"]');
  await page.waitForFunction(() => {
    const editorTab = document.querySelector('#editorTab');
    return !!editorTab && editorTab.classList.contains('active');
  }, null, { timeout: 20000 });
  await page.waitForSelector('#editorTerminalOutput', { state: 'attached', timeout: 20000 });
  await page.waitForSelector('#editorExecuteBtn', { state: 'attached', timeout: 20000 });

  await page.waitForFunction(() => {
    const canvas = document.querySelector<HTMLCanvasElement>('#editorVimCanvas');
    return canvas && canvas.width > 0 && canvas.height > 0
      && document.querySelector('#editorStatus')?.textContent === 'vim.wasm ready';
  }, null, { timeout: 60000 });
  await page.click('#editorExecuteBtn');
  await page.waitForFunction(() =>
    document.querySelector<HTMLElement>('#editorTerminalOutput')?.dataset.terminalText?.includes('=> "bits=8"'),
    null, { timeout: 25000 });
  // Change the last line in Vim itself and execute without saving.
  await page.click('#editorVimCanvas');
  await page.keyboard.press('Escape');
  await page.keyboard.press('Shift+G');
  await page.keyboard.type('cc17 + 5');
  await page.keyboard.press('Escape');
  await page.click('#editorExecuteBtn');
  await page.waitForFunction(() =>
    document.querySelector<HTMLElement>('#editorTerminalOutput')?.dataset.terminalText?.includes('=> 22'),
    null, { timeout: 25000 });
  await runEditorTerminalCommand(page, '6 * 7', '=> 42');

  await page.waitForFunction(() => {
    const text = document.querySelector('#editorTraceMeta')?.textContent || '';
    return /Tracing \d+ IO signals/.test(text);
  }, null, { timeout: 60000 });

  await page.click('[data-tab="ioTab"]');
  await page.setViewportSize({ width: 1000, height: 690 });
  await page.click('[data-tab="vcdTab"]');
  await page.click('[data-tab="editorTab"]');
  await page.locator('#editorVimCanvas').waitFor({ state: 'visible' });
  assert.deepEqual(pageErrors, [], `Unhandled page errors: ${pageErrors.join(' | ')}`);
  assert.deepEqual(consoleErrors, [], `Console errors: ${consoleErrors.join(' | ')}`);
});
