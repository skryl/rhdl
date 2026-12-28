// A page can have both Signals and editor waveforms. Subscribe only visible
// views, without importing p5 or a DOM module into the simulator code.
const listeners = new WeakMap<object, Set<() => void>>();

export function observeWaveformChanges(runtime: object, requestDraw: () => void) {
  const views = listeners.get(runtime) ?? new Set<() => void>();
  views.add(requestDraw);
  listeners.set(runtime, views);
  return () => {
    if (!views.delete(requestDraw)) return;
    if (!views.size) listeners.delete(runtime);
  };
}

export function invalidateWaveforms(runtime: object) {
  listeners.get(runtime)?.forEach(requestDraw => requestDraw());
}
