export const dotsPerFrame = 154 * 456;

export interface HardwareFrame {
  frame: number;
  dots: number;
  observedAt: number | null;
}

function intervalsMs(intervals: number[]) {
  return {
    below24: intervals.filter(ms => ms < 24).length,
    from24To42: intervals.filter(ms => ms >= 24 && ms < 42).length,
    atLeast42: intervals.filter(ms => ms >= 42).length
  };
}

export interface IdleCallback {
  callback: number;
  frame: number;
  // A positive value means the hardware clock finished after this poll.
  clockLagMs: number;
}

// Include callbacks on which no new image appeared. A completed WASM call
// can still be waiting on serialization, message delivery or display pacing.
export function refreshMetrics(
  samples: (HardwareFrame & { clockAt: number })[], callbacks: { at: number, polledAt: number }[],
  idle?: IdleCallback[]
) {
  const intervals: number[] = [];
  const lead: number[] = [];
  let waitingForClock = 0;
  let afterClock = 0;
  let next = 1;
  for (let i = 1; i < callbacks.length; i++) {
    const { at, polledAt } = callbacks[i];
    intervals.push(at - callbacks[i - 1].at);
    while (samples[next]?.observedAt === null) next++;
    if (!samples[next]) throw new Error('Missing final presentation');
    if (at === samples[next].observedAt) {
      lead.push(at - samples[next++].clockAt);
    } else {
      const clockLagMs = samples[next].clockAt - polledAt;
      if (clockLagMs > 0) waitingForClock++;
      else afterClock++;
      idle?.push({ callback: i, frame: samples[next].frame, clockLagMs });
    }
  }
  lead.sort((a, b) => a - b);
  return {
    intervalsMs: intervalsMs(intervals), waitingForClock, afterClock,
    shortestLeadMs: lead[0], medianLeadMs: lead[Math.floor(lead.length / 2)], longestLeadMs: lead.at(-1)
  };
}

// The first animation-frame callback starts the stopwatch. A repeated
// repaint at the same hardware frame number never earns another frame.
export function frameMetrics(samples: HardwareFrame[]) {
  const distinct = new Set<number>();
  let last = samples[0];
  let lastObserved: HardwareFrame | undefined;
  let count = 0;
  let largestGap = 0;
  const intervals: number[] = [];
  for (const sample of samples) {
    if (sample.frame < last.frame || sample.dots < last.dots) throw new Error('Board restarted during measurement');
    last = sample;
    distinct.add(sample.frame);
    if (sample.observedAt === null || sample.frame === lastObserved?.frame) continue;
    if (lastObserved) {
      largestGap = Math.max(largestGap, sample.frame - lastObserved.frame - 1);
      const interval = sample.observedAt - lastObserved.observedAt!;
      if (interval <= 0) throw new Error('Invalid elapsed time');
      intervals.push(interval);
    }
    lastObserved = sample;
    count++;
  }
  const first = samples[0];
  if (count < 2 || first.observedAt === null || last.observedAt === null) {
    throw new Error('Need at least two observed boundary frames');
  }
  const elapsedMs = last.observedAt - first.observedAt;
  if (elapsedMs <= 0) throw new Error('Invalid elapsed time');
  const completed = last.frame - first.frame;
  const submitted = distinct.size - 1;
  const observed = count - 1;
  const dots = last.dots - first.dots;
  const perSecond = 1000 / elapsedMs;
  intervals.sort((a, b) => a - b);
  return {
    elapsedMs, dots, completed, submitted, observed,
    repeated: samples.length - distinct.size, missing: completed - observed, largestGap,
    intervalsMs: intervalsMs(intervals),
    p95FrameMs: intervals[Math.ceil(intervals.length * 0.95) - 1],
    longestFrameMs: intervals.at(-1),
    modelFps: dots / dotsPerFrame * perSecond,
    submittedFps: submitted * perSecond,
    observedFps: observed * perSecond
  };
}

// A 60 Hz display and the physical 59.7275 Hz LCD drift relative to one
// another. Allow one LCD refresh for the measured RAF boundary positions.
export function nativeTiming({ elapsedMs, dots }: { elapsedMs: number; dots: number }) {
  const expectedMs = dots * 1000 / 4194304;
  const driftMs = elapsedMs - expectedMs;
  return { expectedMs, driftMs, onTime: Math.abs(driftMs) <= dotsPerFrame * 1000 / 4194304 };
}
