import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { compileMLIR } from '@circt/core';
import { simulate } from '@circt/sim';
import { counter, counterBench } from './counter.mjs';

test('the frontend emits a standalone HW module with source locations', async () => {
  const mlir = counter(4);
  assert.match(mlir, /hw.module @Counter/);
  const source = (await readFile(new URL('counter.mjs', import.meta.url), 'utf8')).split('\n');
  const locations = [...mlir.matchAll(/loc\("counter\.mjs":(\d+):(\d+)\)/g)];
  assert.deepEqual(locations.map(([, line, col]) =>
    source[Number(line) - 1].slice(Number(col) - 1).split(' ')[0]), ['seq.compreg', 'comb.add']);
  assert.doesNotMatch(mlir, /arc\.sim/);
  const binary = await compileMLIR(mlir);
  assert.deepEqual([...binary.slice(0, 4)], [77, 76, 239, 82]);
});

test('Arcilator observes every rising edge, including unsigned overflow', async () => {
  const binary = await compileMLIR(counterBench(2, 5));
  const result = await simulate(binary);
  assert.deepEqual(result.samples.map(sample => sample.value), [1n, 2n, 3n, 0n, 1n]);
});

test('widths and cycle counts are checked before generating MLIR', () => {
  for (const invalid of [-1, 0, 1.1, Infinity, 65, '8']) {
    assert.throws(() => counter(invalid), RangeError);
  }
  for (const invalid of [-1, 0, 1025, 1.1, '1']) {
    assert.throws(() => counterBench(8, invalid), RangeError);
  }
});
