// Check the published vectors without requiring any frontend or simulator.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const vectors = JSON.parse(readFileSync(new URL('../counter.json', import.meta.url), 'utf8'));

test('counter v1 includes rollover and a wider count', () => {
  assert.equal(vectors.format, 'circt.conformance.counter.v1');
  assert.ok(Array.isArray(vectors.cases) && vectors.cases.length > 0);
  assert.ok(vectors.cases.some(({ bits, counts }) => bits === 2 && counts.includes(0)));
  assert.ok(vectors.cases.some(({ bits, counts }) => bits === 5 && counts.includes(4)));
});

for (const { bits, counts } of vectors.cases) {
  test(`${bits}-bit counter increments after the reset edge`, () => {
    assert.ok(Number.isInteger(bits) && bits >= 1 && bits <= 64);
    assert.ok(Array.isArray(counts) && counts.length > 0);
    const modulus = 1n << BigInt(bits);
    for (const [index, value] of counts.entries()) {
      assert.ok(Number.isSafeInteger(value) && value >= 0);
      assert.equal(BigInt(value), BigInt(index + 1) % modulus, `clock edge ${index + 1}`);
    }
  });
}
