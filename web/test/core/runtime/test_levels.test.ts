import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createStaticServer, serverBaseUrl } from '../../integration/browser_test_harness';
import { excludedBrowserTests } from '../../scripts/test_levels';

test('medium omits only xv6 shell boots and unavailable mruby cases', () => {
  const shells = ['riscv_ghostty_uart_shell.test.ts', 'riscv_wasm_shell_boot.test.ts'];
  const mruby = ['editor_tab.test.ts', 'terminal_mirb.test.ts'];
  assert.deepEqual(excludedBrowserTests('med', () => true).sort(), shells);
  assert.deepEqual(excludedBrowserTests('med', path => !path.endsWith('mirb.wasm')).sort(),
    [...shells, ...mruby].sort());
});

test('full includes every suite and reports missing prerequisites before running tests', () => {
  assert.deepEqual(excludedBrowserTests('full', () => true), []);
  assert.throws(() => excludedBrowserTests('full', path => !path.endsWith('mirb.js')), /web:mruby/);
  assert.throws(() => excludedBrowserTests('full', path => !path.endsWith('xv6_fs.img')), /web:generate/);
  assert.throws(() => excludedBrowserTests('full', path => path !== 'dist/assets/pkg/mirb.js'), /web:mruby/);
  assert.throws(() => excludedBrowserTests('med', path => !path.endsWith('index.html')), /web:check/);
});

test('production browser tests serve only exact files in dist', async t => {
  const root = mkdtempSync(join(tmpdir(), 'rhdl-browser-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(join(root, 'dist'));
  writeFileSync(join(root, 'dist', 'index.html'), 'bundle');
  writeFileSync(join(root, 'dist', 'main.js'), 'built');
  writeFileSync(join(root, 'missing.js'), 'source');

  for (const distOnly of [false, true]) {
    const server = await createStaticServer(root, { distOnly });
    try {
      const base = serverBaseUrl(server);
      assert.equal(await (await fetch(base)).text(), 'bundle');
      assert.equal(await (await fetch(base + '/main.js')).text(), 'built');
      for (const path of ['/missing.js', '/main']) {
        const response = await fetch(base + path);
        assert.equal(response.status, distOnly ? 404 : 200, path);
        await response.text();
      }
    } finally {
      server.close();
    }
  }
});
