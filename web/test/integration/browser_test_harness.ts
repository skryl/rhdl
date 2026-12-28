import { createServer } from 'node:http';
import { access, readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import type { Server } from 'node:http';
import type { TestContext } from 'node:test';
import type { Browser, Page } from 'playwright';

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.ts': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm',
  '.bin': 'application/octet-stream',
  '.rom': 'application/octet-stream',
  '.txt': 'text/plain; charset=utf-8',
  '.map': 'application/json; charset=utf-8'
};

function isPathInside(parent: string, target: string) {
  const rel = path.relative(parent, target);
  return rel && !rel.startsWith('..') && !path.isAbsolute(rel);
}

function withExtensionFallback(absPath: string): string[] {
  const ext = path.extname(absPath);
  if (ext) {
    return [absPath];
  }
  return [absPath, `${absPath}.js`, `${absPath}.mjs`, `${absPath}.ts`];
}

export async function createStaticServer(rootDir: string, { distOnly = false } = {}): Promise<Server> {
  const distDir = path.resolve(rootDir, 'dist');

  const server = createServer(async (req, res) => {
    res.setHeader('Cross-Origin-Opener-Policy', 'same-origin');
    res.setHeader('Cross-Origin-Embedder-Policy', 'require-corp');
    res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
    try {
      const rawUrl = req.url || '/';
      const urlPath = decodeURIComponent(rawUrl.split('?')[0]);
      const requestedPath = urlPath === '/' ? '/index.html' : urlPath;
      const distPath = path.resolve(distDir, `.${requestedPath}`);
      const rootPath = path.resolve(rootDir, `.${requestedPath}`);
      // Production checks must request real bundle files, without resolving
      // missing assets or extensionless module paths from the checkout.
      const candidates = distOnly ? [distPath] : [distPath, rootPath].flatMap(withExtensionFallback);

      for (const absPath of candidates) {
        if (!isPathInside(distOnly ? distDir : rootDir, absPath)) {
          continue;
        }
        try {
          const body = await readFile(absPath);
          const ext = path.extname(absPath).toLowerCase();
          res.setHeader('Content-Type', (MIME as Record<string, string>)[ext] || 'application/octet-stream');
          res.writeHead(200);
          res.end(body);
          return;
        } catch (_err: unknown) {
          // Try next candidate.
        }
      }

      res.writeHead(404);
      res.end('Not found');
    } catch (_err: unknown) {
      res.writeHead(404);
      res.end('Not found');
    }
  });

  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()));
  return server;
}

// The default Apple II preset loads on startup. The status element exists
// before the simulator is ready, and reloading it replaces the active graph.
export async function waitForApple2Startup(page: Page): Promise<void> {
  await page.waitForFunction(() => {
    const status = document.querySelector('#runnerStatus')?.textContent || '';
    return status.includes('Apple II System Runner')
      && !!document.querySelector('#runnerSelect:enabled')
      && !!document.querySelector('#loadRunnerBtn:enabled');
  }, null, { timeout: 120000 });
}

// The Apple II may have already logged a successful load. Match this
// runner's address and file together before exercising its software.
export async function waitForDefaultBin(page: Page, asset: string, offset: number, timeout = 30000) {
  const result = await page.waitForFunction(({ loaded, missing }) => {
    const log = document.querySelector('#eventLog')?.textContent || '';
    if (log.includes(loaded)) return 'loaded';
    if (log.includes(missing)) return 'missing';
    return null;
  }, {
    loaded: `Loaded default bin (main) @ 0x${offset.toString(16)}: ${asset}`,
    missing: `Default bin load skipped (404): ${asset}`
  }, { timeout, polling: 100 });

  const loaded = await result.jsonValue() === 'loaded';
  await result.dispose();
  if (!loaded && process.env.RHDL_TEST_DIST_ONLY === '1') {
    throw new Error(`Production bundle is missing the default program ${asset}`);
  }
  return loaded;
}

export function serverBaseUrl(server: Server): string {
  const addr = server.address();
  if (!addr || typeof addr === 'string') {
    throw new Error('Unable to determine static server address');
  }
  return `http://127.0.0.1:${addr.port}`;
}

export function resolveWebRoot(metaUrl: string): string {
  return path.resolve(path.dirname(fileURLToPath(metaUrl)), '..', '..');
}

export const optionalAssets = {
  mirb: {
    tests: ['editor_tab.test.ts', 'terminal_mirb.test.ts'],
    files: ['pkg/mirb.js', 'pkg/mirb.wasm'],
    task: 'web:mruby'
  },
  xv6: {
    tests: ['riscv_ghostty_uart_shell.test.ts', 'riscv_wasm_shell_boot.test.ts'],
    files: ['fixtures/riscv/software/bin/xv6_kernel.bin', 'fixtures/riscv/software/bin/xv6_fs.img'],
    task: 'web:generate'
  }
};

type BrowserTestOptions = {
  assets?: keyof typeof optionalAssets;
  args?: string[];
};

// Optional source assets can be absent in a developer checkout.
// Missing packaged assets always fail an explicit production check.
export async function startBrowserTest(t: TestContext, { assets, args }: BrowserTestOptions = {}) {
  const webRoot = resolveWebRoot(import.meta.url);
  const distOnly = process.env.RHDL_TEST_DIST_ONLY === '1';
  const assetRoot = distOnly ? path.join(webRoot, 'dist') : webRoot;
  if (assets) {
    const { files, task } = optionalAssets[assets];
    for (const file of files) {
      try {
        await access(path.join(assetRoot, 'assets', file));
      } catch (err) {
        if (distOnly || (err as NodeJS.ErrnoException).code !== 'ENOENT') throw err;
        t.skip(`Missing ${file}. Run bundle exec rake ${task} before bundling.`);
        return;
      }
    }
  }

  let browser: Browser;
  try {
    const { chromium } = await import('playwright');
    browser = await chromium.launch({ headless: true, args });
  } catch (err) {
    if (process.env.RHDL_REQUIRE_CHROMIUM === '1') throw err;
    const message = String(err);
    if (/Cannot find (module|package) ['"]playwright['"]/.test(message)) {
      t.skip('Install Playwright with bun install in web/');
    } else if (message.includes("Executable doesn't exist at")) {
      t.skip('Install Chromium with bunx playwright install chromium in web/');
    } else {
      throw err;
    }
    return;
  }

  t.after(() => browser.close());
  const server = await createStaticServer(webRoot, { distOnly });
  t.after(() => { server.close(); });
  return { browser, baseUrl: serverBaseUrl(server), webRoot };
}
