import test from 'node:test';
import assert from 'node:assert/strict';

import { startBrowserTest, waitForApple2Startup } from './browser_test_harness';

const WEBGL_LAUNCH_ARGS = ['--use-angle=swiftshader', '--enable-webgl', '--ignore-gpu-blocklist'];

type WireProbe = {
  wrappedContexts: number;
  lineDrawCalls: number;
  maxSegments: number;
  invalidWireDraws: number;
  legendPaints: number;
  duplicateLegends: number;
};

type UxState = {
  components?: {
    graphRenderBackend?: string;
    graph?: {
      renderList?: {
        wires?: { bendPoints?: unknown[] }[];
      };
    };
  };
};

type WindowWithProbeState = Window & {
  __RHDL_WEBGL_WIRE_PROBE__?: WireProbe;
  __RHDL_UX_STATE__?: UxState;
};

type ProbeableWebGL2Context = WebGL2RenderingContext & {
  __rhdlWireProbeWrapped?: boolean;
};

test('schematic webgl renderer draws all wires with instanced segments and per-vertex corners', { timeout: 180000 }, async (t) => {
  const session = await startBrowserTest(t, { args: WEBGL_LAUNCH_ARGS });
  if (!session) return;
  const { browser, baseUrl } = session;

  const page = await browser.newPage({ viewport: { width: 1920, height: 1600 } });
  // Playwright checks button stability across rendered frames. On software
  // WebGL those frames need the same budget as the panel and canvas below.
  page.setDefaultTimeout(120000);
  const pageErrors: string[] = [];
  const consoleErrors: string[] = [];
  // A rendering worker can load successfully and then fail to get a
  // context on the transferred canvas. The page must recover a usable one.
  let attempts = 0;
  await page.route('**/schematic_render_worker.js', route => {
    attempts++;
    return route.fulfill({
      contentType: 'application/javascript',
      body: "self.onmessage = () => self.postMessage({ type: 'error', error: 'context unavailable' });"
    });
  });

  await page.addInitScript(() => {
    const probe: WireProbe = {
      wrappedContexts: 0,
      lineDrawCalls: 0,
      maxSegments: 0,
      invalidWireDraws: 0,
      legendPaints: 0,
      duplicateLegends: 0
    };
    (window as WindowWithProbeState).__RHDL_WEBGL_WIRE_PROBE__ = probe;
    // Simulate a page where policy blocks creation of layout workers.
    globalThis.Worker = class extends Worker {
      constructor(url: string | URL, options?: WorkerOptions) {
        if (String(url).endsWith('/elk-worker.min.js')) throw new Error('layout worker blocked');
        super(url, options);
      }
    };

    const seen = new WeakMap<HTMLCanvasElement, string>();
    const clear = CanvasRenderingContext2D.prototype.clearRect;
    CanvasRenderingContext2D.prototype.clearRect = function(...args) {
      const canvas = this.canvas;
      if (canvas.closest('#componentVisual') && canvas.style.position === 'absolute') {
        const theme = document.querySelector<HTMLSelectElement>('#themeSelect')?.value;
        const key = [canvas.width, canvas.height, theme].join('/');
        if (seen.get(canvas) === key) probe.duplicateLegends++;
        seen.set(canvas, key);
        probe.legendPaints++;
      }
      clear.apply(this, args);
    };

    const proto = globalThis.HTMLCanvasElement?.prototype;
    if (!proto || typeof proto.getContext !== 'function') {
      return;
    }

    const originalGetContext = proto.getContext;
    proto.getContext = function patchedGetContext(this: HTMLCanvasElement, type: unknown, ...args: unknown[]) {
      const context = Reflect.apply(
        originalGetContext as (...innerArgs: unknown[]) => unknown,
        this,
        [type, ...args]
      );

      if (type !== 'webgl2' || !context || typeof context !== 'object') {
        return context as ReturnType<typeof originalGetContext>;
      }

      const ctx = context as ProbeableWebGL2Context;
      if (ctx.__rhdlWireProbeWrapped) {
        return context as ReturnType<typeof originalGetContext>;
      }

      ctx.__rhdlWireProbeWrapped = true;
      probe.wrappedContexts += 1;

      const draw = ctx.drawArraysInstanced.bind(ctx);
      ctx.drawArraysInstanced = function drawInstances(mode, first, count, instances) {
        draw(mode, first, count, instances);
        if (mode !== ctx.TRIANGLE_STRIP) return;
        probe.lineDrawCalls++;
        probe.maxSegments = Math.max(probe.maxSegments, instances);
        const valid = [1, 1, 1, 1, 0].every((value, index) =>
          ctx.getVertexAttrib(index, ctx.VERTEX_ATTRIB_ARRAY_DIVISOR) === value);
        if (!valid || first !== 0 || count !== 4 || ctx.getError() !== ctx.NO_ERROR) {
          probe.invalidWireDraws++;
        }
      };

      return context as ReturnType<typeof originalGetContext>;
    } as typeof proto.getContext;
  });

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
  await waitForApple2Startup(page);

  await page.click('[data-tab="componentGraphTab"]');
  await page.waitForFunction(() => {
    const panel = document.querySelector('#componentGraphTab');
    return !!panel && panel.classList.contains('active');
  }, null, { timeout: 120000 });
  await page.waitForSelector('#componentVisual canvas', { state: 'attached', timeout: 120000 });
  await page.waitForFunction(() => {
    const state = (window as WindowWithProbeState).__RHDL_UX_STATE__;
    const graph = state?.components?.graph;
    const renderList = graph?.renderList;
    if (!renderList?.wires?.some(wire => (wire.bendPoints?.length ?? 0) >= 2)) {
      return false;
    }
    // The provisional graph can report WebGL before the worker answers.
    const probe = (window as WindowWithProbeState).__RHDL_WEBGL_WIRE_PROBE__!;
    return state?.components?.graphRenderBackend === 'webgl' && probe.lineDrawCalls > 0;
  }, null, { timeout: 120000 });

  await page.click('#componentGraphZoomInBtn');
  await page.click('#componentGraphZoomOutBtn');
  assert.equal(attempts, 1, 'must try the rendering worker once');
  assert.match(await page.innerText('#backendStatus'), /worker/, 'simulation should remain in its worker');
  const countLegends = () => page.evaluate(() =>
    (window as WindowWithProbeState).__RHDL_WEBGL_WIRE_PROBE__!.legendPaints);
  const beforeTheme = await countLegends();
  assert.ok(beforeTheme > 0);
  const theme = await page.inputValue('#themeSelect');
  await page.selectOption('#themeSelect', theme === 'original' ? 'shenzhen' : 'original');
  await page.click('#componentGraphZoomInBtn');
  const afterTheme = await countLegends();
  assert.ok(afterTheme > beforeTheme, 'a new theme must recolor the overlay');
  await page.setViewportSize({ width: 1440, height: 1080 });
  await page.click('#componentGraphZoomOutBtn');
  assert.ok(await countLegends() > afterTheme, 'resizing must reposition the legend');

  const probeState = await page.evaluate(() => {
    const state = (window as WindowWithProbeState).__RHDL_UX_STATE__;
    const graph = state?.components?.graph;
    const wireCount = Array.isArray(graph?.renderList?.wires) ? graph.renderList.wires.length : 0;
    const probe = (window as WindowWithProbeState).__RHDL_WEBGL_WIRE_PROBE__;
    return {
      backend: state?.components?.graphRenderBackend || null,
      wireCount,
      wrappedContexts: Number(probe?.wrappedContexts || 0),
      lineDrawCalls: Number(probe?.lineDrawCalls || 0),
      maxSegments: Number(probe?.maxSegments || 0),
      duplicateLegends: Number(probe?.duplicateLegends || 0),
      invalidWireDraws: Number(probe?.invalidWireDraws || 0)
    };
  });

  assert.equal(attempts, 1, 'rebuilding after a theme change must not retry the failed worker');
  assert.equal(probeState.backend, 'webgl', 'probe should run in webgl mode');
  assert.ok(probeState.wireCount > 0, 'schematic should include wire elements');
  assert.ok(probeState.wrappedContexts > 0, 'probe should wrap at least one WebGL context');
  assert.ok(probeState.lineDrawCalls > 0, 'wire pass should emit TRIANGLE_STRIP line draws');
  assert.ok(probeState.maxSegments >= probeState.wireCount, 'a single pass should cover all routed wires');
  assert.equal(probeState.invalidWireDraws, 0, 'invalid WebGL status or wire attributes');
  assert.equal(probeState.duplicateLegends, 0, 'zoom or signal updates repainted the static legend');

  assert.deepEqual(pageErrors, [], `Unhandled page errors: ${pageErrors.join(' | ')}`);
  assert.deepEqual(consoleErrors, [], `Console errors: ${consoleErrors.join(' | ')}`);
});
