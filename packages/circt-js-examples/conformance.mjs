import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { compileMLIR } from '@circt/core';
import { simulate } from '@circt/sim';
import { counterBench } from './counter.mjs';

const fixture = new URL('../circt-conformance/counter.json', import.meta.url);
const { format, cases } = JSON.parse(await readFile(fixture, 'utf8'));
assert.equal(format, 'circt.conformance.counter.v1');
assert.ok(Array.isArray(cases) && cases.length > 0, 'missing counter cases');

for (const { bits, counts } of cases) {
  test(`JavaScript and Arcilator match the ${bits}-bit counter waveform`, async () => {
    const bytecode = await compileMLIR(counterBench(bits, counts.length));
    const { samples } = await simulate(bytecode);
    assert.deepEqual(samples.map(({ name, value }) => [name, value]),
      counts.map(count => ['count', BigInt(count)]));
  });
}
