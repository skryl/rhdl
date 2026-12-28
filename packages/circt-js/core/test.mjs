import test from 'node:test';
import assert from 'node:assert/strict';
import { compileMLIR, verify, InvalidModule } from '@circt/core';
const module = 'hw.module @A(in %a: i8, out y: i8) { hw.output %a : i8 }';

test('verify and round-trip bytecode', async () => {
  const result = await compileMLIR(module);
  assert.deepEqual([...result.slice(0, 4)], [77, 76, 239, 82]);
  await verify(result);
});
test('preserve compiler diagnostics', async () => {
  await assert.rejects(verify(module.replace('output %a', 'output %missing')),
    err => err instanceof InvalidModule && err.message.includes('missing'));
});
test('report unavailable compiler', async () => {
  const old = process.env.PATH;
  try {
    process.env.PATH = '';
    await assert.rejects(verify(module), { code: 'ENOENT' });
  } finally {
    process.env.PATH = old;
  }
});
