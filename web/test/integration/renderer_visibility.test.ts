import test from 'node:test';
import assert from 'node:assert/strict';
import type { Page } from 'playwright';
import { startBrowserTest, waitForApple2Startup } from './browser_test_harness';

type Counts = Record<string, number>;

declare global {
  interface Window {
    rendererCounts: Counts;
  }
}

async function installProbe(page: Page) {
  await page.addInitScript(() => {
    window.rendererCounts = {};
    function count(key: string) {
      const counts = window.rendererCounts;
      counts[key] = (counts[key] || 0) + 1;
    }
    // Include both the offscreen schematic worker and its main-thread fallback.
    const post = Worker.prototype.postMessage;
    Worker.prototype.postMessage = function(message: unknown, ...args: unknown[]) {
      const packet = message as {
        type?: string; renderList?: unknown; activity?: Uint8Array;
        module?: WebAssembly.Module; backend?: string; command?: { type: string; mapped: boolean };
      };
      if (packet?.module && packet.backend) {
        this.addEventListener('message', event => {
          if (event.data?.result?.snapshot?.screens?.length) count('ioTab:batchScreens');
        });
      }
      if (packet?.command?.type === 'screen') {
        count(packet.command.mapped ? 'ioTab:text' : 'ioTab:hires');
      }
      if (packet?.type === 'render' && (packet.renderList || packet.activity)) {
        count('componentGraphTab');
        count(packet.renderList ? 'componentGraphTab:geometry' : 'componentGraphTab:activity');
      }
      Reflect.apply(post, this, [message, ...args]);
    };
    function hook(proto: object, name: string) {
      const method = Reflect.get(proto, name);
      if (!method) return;
      Reflect.set(proto, name, function(this: CanvasRenderingContext2D, ...args: unknown[]) {
        const root = this.canvas.getRootNode();
        const host = root instanceof ShadowRoot ? root.host : this.canvas;
        const panel = host.closest('.tab-panel, #terminalPanel');
        if (panel?.id === 'componentGraphTab' && (host as HTMLElement).style.position === 'absolute') {
          count('componentGraphTab:legend');
        } else if (panel) count(panel.id);
        if (panel?.id === 'vcdTab' && name === 'stroke') count('vcdTab:strokes');
        return Reflect.apply(method, this, args);
      });
    }
    for (const name of ['fillText', 'fillRect', 'clearRect', 'drawImage', 'putImageData', 'stroke']) {
      hook(CanvasRenderingContext2D.prototype, name);
    }
    for (const name of ['drawElements', 'drawArrays', 'drawElementsInstanced', 'drawArraysInstanced']) {
      if (globalThis.WebGL2RenderingContext) hook(WebGL2RenderingContext.prototype, name);
    }
    document.addEventListener('DOMContentLoaded', () => {
      for (const panel of document.querySelectorAll('.tab-panel, #terminalPanel, #simStatus')) {
        new MutationObserver(() => count(panel.id + ':dom')).observe(panel, {
          subtree: true, childList: true, characterData: true
        });
      }
    });
  });
}

async function samplePanel(page: Page, tab = 'ioTab') {
  await page.click('[data-tab="' + tab + '"]');
  return page.evaluate(async () => {
    const nextFrame = () => new Promise(requestAnimationFrame);
    // Allow in-flight layout and visibility callbacks to settle before counting.
    for (let i = 0; i < 5; i++) await nextFrame();
    window.rendererCounts = {};
    for (let i = 0; i < 15; i++) await nextFrame();
    return window.rendererCounts;
  });
}

test('hidden panels stop rendering during live simulation and resume on demand', { timeout: 180000 }, async (t) => {
  const session = await startBrowserTest(t);
  if (!session) return;
  const page = await session.browser.newPage({ viewport: { width: 1600, height: 1200 } });
  const errors: string[] = [];
  page.on('pageerror', err => errors.push(String(err)));
  await installProbe(page);
  await page.goto(session.baseUrl + '/index.html', { waitUntil: 'domcontentloaded' });
  await waitForApple2Startup(page);
  await page.evaluate(() => {
    // Lit can rebuild a shadow tree without a mutation in the panel itself.
    for (const el of document.querySelectorAll('.tab-panel [id]')) {
      const render = Reflect.get(el, 'render');
      if (typeof render !== 'function') continue;
      const key = el.closest('.tab-panel')!.id + ':render:' + el.id;
      Reflect.set(el, 'render', function(this: Element, ...args: unknown[]) {
        const counts = window.rendererCounts;
        counts[key] = (counts[key] || 0) + 1;
        return Reflect.apply(render, this, args);
      });
    }
  });
  // Keep the UI responsive even on a slow software backend.
  await page.fill('#runBatch', '20');
  await page.fill('#uiUpdateCycles', '20');
  await page.click('#runBtn');
  await page.waitForFunction(() => document.querySelector('#simStatus')?.textContent?.includes('RUNNING'));
  const first = await samplePanel(page);
  assert.equal(first['ioTab:batchScreens'] || 0, 0, 'sent screen buffers with every clock batch');
  await page.check('#toggleHires');
  const hires = await samplePanel(page);
  await page.uncheck('#toggleHires');
  const text = await samplePanel(page);
  for (const [sample, visible, hidden] of [[hires, 'hires', 'text'], [text, 'text', 'hires']] as const) {
    const reads = sample['ioTab:' + visible];
    assert.ok(reads > 0 && reads <= 16, `read ${visible} ${reads} times in 15 refreshes`);
    assert.equal(sample['ioTab:' + hidden] || 0, 0, 'read inactive display mode');
  }
  assert.ok(hires.ioTab > 0, 'active high-resolution canvas');

  for (const tab of ['memoryTab', 'componentTab', 'componentGraphTab', 'vcdTab', 'editorTab']) {
    await page.evaluate(() => { window.rendererCounts = {}; });
    await page.click('[data-tab="' + tab + '"]');
    if (tab === 'componentGraphTab') {
      await page.waitForSelector('#componentVisual canvas', { timeout: 90000 });
      await page.waitForFunction(() => document.querySelector('#componentGraphMeta')?.textContent?.includes('layout=elk'));
      await page.click('#componentGraphZoomInBtn');
    }
    if (tab === 'editorTab') {
      await page.waitForSelector('#editorTerminalOutput canvas');
      // The Vim worker may finish its first paint well after Ghostty mounted.
      await page.waitForFunction(() => document.getElementById('editorStatus')?.textContent === 'vim.wasm ready');
    }
    const key = tab === 'memoryTab' ? 'memoryTab:render:memoryDump'
      : tab === 'componentTab' ? 'componentTab:render:componentSignalBody' : tab;
    await page.waitForFunction(id => window.rendererCounts[id] > 0, key);
  }
  await page.click('[data-tab="ioTab"]');
  await page.click('#terminalToggleBtn');
  await page.waitForSelector('#terminalOutput canvas');
  await page.waitForFunction(() => window.rendererCounts.terminalPanel > 0);
  await page.click('#terminalOutput');
  await page.keyboard.type('status');
  await page.keyboard.press('Enter');
  await page.waitForFunction(() => document.getElementById('terminalOutput')?.dataset.terminalText?.includes('runner=apple2'));
  await page.click('#terminalToggleBtn');
  const after = await samplePanel(page);
  assert.equal(await page.locator('#terminalOutput canvas, #editorTerminalOutput canvas').count(), 0);
  await page.click('#traceStartBtn');
  await page.waitForFunction(() => document.querySelector('#traceStatus')?.textContent?.includes('Trace enabled'));
  const tracing = await samplePanel(page);
  const signals = await samplePanel(page, 'vcdTab');
  const watchCount = await page.evaluate(() =>
    (window as Window & { __RHDL_UX_STATE__?: { watchRows: unknown[] } }).__RHDL_UX_STATE__?.watchRows.length);
  assert.ok(watchCount);
  // Each refresh draws one axis plus a grid line and a trace per row.
  const maxStrokes = 15 * (1 + 2 * watchCount);
  assert.ok(signals['vcdTab:strokes'] > 0 && signals['vcdTab:strokes'] <= maxStrokes,
    `drew ${signals['vcdTab:strokes']} strokes for ${watchCount} signals in 15 refreshes`);
  await page.click('#pauseBtn');
  const paused = await samplePanel(page, 'vcdTab');
  assert.equal(paused.vcdTab || 0, 0, 'unchanged paused waveform should not repaint');
  // The first and last visible characters share one interleaved 1 KiB page.
  // A paused view needs a fresh read when it is opened, with no new clocks.
  const pausedStatus = await page.innerText('#simStatus');
  await page.click('[data-tab="memoryTab"]');
  for (const [addr, value] of [['0x0400', '0x5A'], ['0x07F7', '0x21']]) {
    await page.fill('#memoryWriteAddr', addr);
    await page.fill('#memoryWriteValue', value);
    await page.click('#memoryWriteBtn');
  }
  await page.click('[data-tab="ioTab"]');
  await page.waitForFunction(() => {
    const screen = document.getElementById('apple2TextScreen')!.textContent!;
    return screen.startsWith('Z') && screen.endsWith('!');
  });
  assert.equal(await page.innerText('#simStatus'), pausedStatus);
  await page.click('[data-tab="vcdTab"]');
  const expectRepaint = async (change: () => Promise<unknown>) => {
    await page.evaluate(() => { window.rendererCounts = {}; });
    await change();
    await page.waitForFunction(() => window.rendererCounts.vcdTab > 0);
  };
  await expectRepaint(() => page.selectOption('#themeSelect', 'original'));
  await expectRepaint(() => page.setViewportSize({ width: 1440, height: 1080 }));
  await expectRepaint(() => page.click('#traceClearBtn'));
  await expectRepaint(() => page.click('#stepBtn'));
  await page.click('#runBtn');
  const inspector = await samplePanel(page, 'componentTab');
  // Blurring both full-size panel backdrops on each signal update can
  // dominate the visible component renderer on software compositors.
  const filters = await page.locator('.app-shell > .panel').evaluateAll(
    panels => panels.map(panel => getComputedStyle(panel).backdropFilter)
  );
  assert.ok(filters.length > 0);
  assert.ok(filters.every(value => value === 'none'), 'dashboard backdrop filters: ' + filters);
  const graph = await samplePanel(page, 'componentGraphTab');
  await page.click('#traceStopBtn');
  assert.ok(inspector['componentTab:render:componentSignalBody'] > 0, 'live inspector values');
  assert.equal(inspector['componentTab:dom'] || 0, 0, 'rewrote static component details');
  assert.ok(graph['componentGraphTab:render:componentLiveSignals'] > 0, 'live graph values');
  assert.ok(graph.componentGraphTab > 0, 'traced wires');
  assert.equal(graph['componentGraphTab:geometry'] || 0, 0, 'copied the full schematic for live signal updates');
  assert.ok(graph['componentGraphTab:activity'] > 0, 'the rendering worker must receive live wire activity');
  assert.equal(graph['componentGraphTab:legend'] || 0, 0, 'repainted static legend');
  assert.equal(graph['componentGraphTab:render:componentConnectionBody'] || 0, 0, 'rebuilt static connections');
  assert.ok(signals['vcdTab:render:watchTableBody'] > 0);
  assert.ok(signals.vcdTab > 0);
  assert.ok(tracing['ioTab:render:apple2DebugBody'] > 0);
  assert.equal(signals.ioTab || 0, 0, 'hidden I/O canvas painted');
  assert.equal(signals['ioTab:render:apple2DebugBody'] || 0, 0, 'hidden I/O debug table rendered');
  const vimSize = await page.locator('#editorVimCanvas').evaluate((canvas: HTMLCanvasElement) =>
    [canvas.width, canvas.height]);
  assert.ok(vimSize.every(size => size > 0), 'hidden Vim canvas was resized to zero');
  for (const sample of [signals, paused, inspector, graph]) {
    for (const key of ['ioTab:text', 'ioTab:hires', 'ioTab:batchScreens']) {
      assert.equal(sample[key] || 0, 0, 'hidden screen data transferred for ' + key);
    }
    assert.equal(sample.editorTab || 0, 0, 'hidden editor canvas painted');
  }
  for (const sample of [first, after, tracing]) {
    assert.ok(sample['simStatus:dom'] > 0, 'simulation must still be running');
    for (const key of ['memoryTab', 'componentTab', 'componentGraphTab', 'vcdTab', 'editorTab', 'terminalPanel']) {
      assert.deepEqual(Object.keys(sample).filter(name => name.startsWith(key)), [], key + ' updated while hidden');
    }
  }
  await page.click('[data-tab="ioTab"]');
  await page.click('#terminalToggleBtn');
  await page.waitForSelector('#terminalOutput canvas');
  assert.equal(await page.locator('#terminalOutput canvas').count(), 1);
  assert.match(await page.getAttribute('#terminalOutput', 'data-terminal-text') || '', /runner=apple2/);
  await page.click('#terminalToggleBtn');
  for (const tab of ['vcdTab', 'editorTab']) {
    await page.evaluate(() => { window.rendererCounts = {}; });
    await page.click('[data-tab="' + tab + '"]');
    await page.waitForFunction(id => window.rendererCounts[id] > 0, tab);
  }
  await page.waitForFunction(() => {
    const canvas = document.querySelector<HTMLCanvasElement>('#editorVimCanvas')!;
    const bounds = canvas.getBoundingClientRect();
    return bounds.width > 0 && bounds.height > 0
      && Math.abs(bounds.width * devicePixelRatio - canvas.width) < 1
      && Math.abs(bounds.height * devicePixelRatio - canvas.height) < 1;
  });
  assert.deepEqual(errors, []);
});
