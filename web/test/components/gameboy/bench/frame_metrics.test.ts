import test from 'node:test';
import assert from 'node:assert/strict';
import { frameMetrics, nativeTiming, refreshMetrics, type IdleCallback } from '../../../../bench/gameboy_frame_metrics';

const sample = (frame: number, time: number | null, dots = (frame - 800) * 70224) => ({
  frame, dots, observedAt: time
});

test('the first observed frame is a timing boundary and duplicate submissions do not increase FPS', () => {
  const stats = frameMetrics([sample(801, 500), sample(802, 530), sample(802, null), sample(803, 550)]);
  assert.equal(stats.elapsedMs, 50);
  assert.equal(stats.completed, 2);
  assert.equal(stats.submitted, 2);
  assert.equal(stats.repeated, 1);
  assert.equal(stats.observed, 2);
  assert.equal(stats.observedFps, 40);
});

test('unpresented and skipped frame numbers lower the displayed rate even if the model advanced', () => {
  const stats = frameMetrics([sample(801, 0), sample(802, null), sample(805, 100), sample(806, 200)]);
  assert.equal(stats.modelFps, 25);
  assert.equal(stats.submittedFps, 15);
  assert.equal(stats.observedFps, 10);
  assert.equal(stats.missing, 3);
  assert.equal(stats.largestGap, 3);
});

test('a restart or an empty timing interval is invalid', () => {
  assert.throws(() => frameMetrics([sample(802, 1), sample(801, 30)]), /restart/i);
  assert.throws(() => frameMetrics([sample(802, 1), sample(803, 1)]), /elapsed/i);
  assert.throws(() => frameMetrics([sample(802, 1)]), /frames/i);
});

test('presentation latency includes time spent without a submitted image', () => {
  const samples = Array.from({ length: 20 }, (_, i) => sample(801 + i, 16 * i));
  samples.push(sample(821, null), sample(822, 384));
  const stats = frameMetrics(samples);
  assert.equal(stats.p95FrameMs, 16);
  assert.equal(stats.longestFrameMs, 80);
  assert.throws(() => frameMetrics([sample(801, 10), sample(802, 5), sample(803, 30)]), /elapsed/i);
});

test('frame intervals include rendering stalls in the observed interval buckets', () => {
  const frames = [0, 16.6, 40.6, 74, 116, 190].map((time, i) => sample(801 + i, time));
  assert.deepEqual(frameMetrics(frames).intervalsMs, { below24: 1, from24To42: 2, atLeast42: 2 });
});


test('native pacing reports drift from DMG time and rejects both fast and slow playback', () => {
  const periods = 600;
  const duration = periods * 70224 * 1000 / 4194304;
  const check = (elapsedMs: number) => nativeTiming({ elapsedMs, dots: periods * 70224 });
  assert(check(duration + 15).onTime);
  assert(check(duration - 15).onTime);
  assert(!check(duration + 20).onTime);
  assert(!check(duration - 20).onTime);
  assert(!check(10000).onTime, 'exactly 60 Hz is faster than DMG hardware');
});

test('idle animation callbacks separate unfinished clocks from presentation delays', () => {
  const frames = [
    { ...sample(801, 10), clockAt: 4 },
    { ...sample(802, 42), clockAt: 40 },
    { ...sample(803, 130), clockAt: 48 },
  ];
  const times = [10, 26, 42, 58, 88, 130];
  // A page may poll just before a clock batch completes, then report
  // the idle frame to the benchmark observer one callback later.
  const polls = [9, 22, 41, 45, 74, 110];
  const metrics = refreshMetrics(frames, times.map((at, i) => ({ at, polledAt: polls[i] })));
  assert.equal(metrics.waitingForClock, 2);
  assert.equal(metrics.afterClock, 1);
  assert.deepEqual(metrics.intervalsMs, { below24: 3, from24To42: 1, atLeast42: 1 });
  assert.equal(metrics.shortestLeadMs, 2);
  assert.equal(metrics.longestLeadMs, 82);
});

test('idle diagnostics retain order and group callbacks by the hardware frame being awaited', () => {
  const frames = [
    { ...sample(801, 10), clockAt: 4 },
    { ...sample(802, 58), clockAt: 30 },
    { ...sample(803, 90), clockAt: 78 }
  ];
  const callbacks = [10, 26, 42, 58, 74, 90].map(at => ({ at, polledAt: at - 1 }));
  const idle: IdleCallback[] = [];
  const metrics = refreshMetrics(frames, callbacks, idle);
  assert.deepEqual(idle, [
    { callback: 1, frame: 802, clockLagMs: 5 },
    { callback: 2, frame: 802, clockLagMs: -11 },
    { callback: 4, frame: 803, clockLagMs: 5 }
  ]);
  assert.deepEqual(metrics, refreshMetrics(frames, callbacks));
});
