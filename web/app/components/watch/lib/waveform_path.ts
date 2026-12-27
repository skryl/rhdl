type TraceContext = Pick<CanvasRenderingContext2D, 'beginPath' | 'moveTo' | 'lineTo' | 'stroke'>;
type Sample = { t: number; v: number };

// Use one path for a digital signal. Keep both legs of every change,
// including multiple transitions at exactly the same timestamp.
export function strokeWaveform(
  ctx: TraceContext, samples: readonly Sample[], start: number, end: number,
  fallback: number, xFor: (time: number) => number, yFor: (value: number) => number
) {
  // Find the first visible change and carry in the preceding level.
  let first = 0;
  let limit = samples.length;
  while (first < limit) {
    const mid = (first + limit) >>> 1;
    if (samples[mid].t < start) first = mid + 1;
    else limit = mid;
  }
  let y = yFor(first ? samples[first - 1].v : fallback);
  ctx.beginPath();
  ctx.moveTo(xFor(start), y);
  for (let i = first; i < samples.length; i++) {
    const sample = samples[i];
    if (sample.t > end) break;
    const x = xFor(sample.t);
    ctx.lineTo(x, y);
    y = yFor(sample.v);
    ctx.lineTo(x, y);
  }
  ctx.lineTo(xFor(end), y);
  ctx.stroke();
}
