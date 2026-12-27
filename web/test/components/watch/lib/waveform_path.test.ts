import test from 'node:test';
import assert from 'node:assert/strict';
import { strokeWaveform } from '../../../../app/components/watch/lib/waveform_path';

function recording() {
  const points: [number, number][] = [];
  let paths = 0;
  let strokes = 0;
  const ctx = {
    beginPath() { paths++; },
    moveTo(x: number, y: number) { points.push([x, y]); },
    lineTo(x: number, y: number) { points.push([x, y]); },
    stroke() { strokes++; }
  };
  return { ctx, points, counts: () => [paths, strokes] };
}

test('visible trace carries in the last old value and preserves both edges at one tick', () => {
  const { ctx, points, counts } = recording();
  strokeWaveform(ctx, [
    { t: 2, v: 5 }, { t: 8, v: 1 }, { t: 10, v: 2 }, { t: 13, v: 3 },
    { t: 13, v: 4 }, { t: 17, v: 0 }
  ], 10, 17, 0, t => t * 2, v => 10 - v);
  assert.deepEqual(points, [
    [20, 9], [20, 9], [20, 8], [26, 8], [26, 7], [26, 7], [26, 6],
    [34, 6], [34, 10], [34, 10]
  ]);
  assert.deepEqual(counts(), [1, 1]);
});

test('unchanged signals use the latest known level across the visible window', () => {
  for (const series of [[], [{ t: 1, v: 9 }]]) {
    const { ctx, points, counts } = recording();
    strokeWaveform(ctx, series, 2, 4, 7, t => t, v => v);
    const value = series.length ? 9 : 7;
    assert.deepEqual(points, [[2, value], [4, value]]);
    assert.deepEqual(counts(), [1, 1]);
  }
});

test('a dense 1200-tick trace uses one stroke and samples every visible transition', () => {
  const { ctx, points, counts } = recording();
  const trace = Array.from({ length: 5000 }, (_, t) => ({ t, v: t % 2 }));
  strokeWaveform(ctx, trace, 3799, 4999, 0, t => t, v => v);
  assert.equal(points.length, 2 * 1201 + 2);
  for (let i = 0; i <= 1200; i++) {
    assert.deepEqual(points[2 * (i + 1)], [3799 + i, (3799 + i) % 2]);
  }
  assert.deepEqual(counts(), [1, 1]);
});
