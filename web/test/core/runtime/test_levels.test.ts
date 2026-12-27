import test from 'node:test';
import assert from 'node:assert/strict';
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
  assert.throws(() => excludedBrowserTests('med', path => !path.endsWith('index.html')), /web:check/);
});
