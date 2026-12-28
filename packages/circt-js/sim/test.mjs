import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { compileMLIR, InvalidModule } from '@circt/core';
import { simulate } from '@circt/sim';

const reg = await readFile(new URL('register.mlir', import.meta.url), 'utf8');
test('clock edge, with ordered samples of the same signal', async () => {
  const got = await simulate(reg);
  assert.deepEqual(got.samples, [{ name: 'q', value: 0n }, { name: 'q', value: 42n }]);
  assert.match(got.stdout, /q = 2a/i);
});
test('bytecode from core, alternate entry and data', async () => {
  const bc = await compileMLIR(reg.replace('@main', '@bench').replace('42 : i8', '201 : i8'));
  const sim = await simulate(bc, { entry: 'bench' });
  assert.deepEqual(sim.samples.map(s => s.value), [0n, 201n]);
});
test('reports missing simulation entry', async () => {
  await assert.rejects(simulate(reg, { entry: 'missing' }), e => /entry point not found/.test(e.stderr));
});
test('preserves invalid MLIR diagnostics', async () => {
  await assert.rejects(simulate('invalid.module'), InvalidModule);
});
test('rejects invalid options', async () => {
  await assert.rejects(simulate(reg, { entry: '--version' }), TypeError);
  await assert.rejects(simulate(reg, { timeoutMs: 0 }), RangeError);
});
