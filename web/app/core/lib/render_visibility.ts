/**
 * Track a canvas host, including ancestors hidden by panel switches. Observing
 * the host avoids a layout read on every frame and works before canvas creation.
 */
export function observeRenderVisibility(host: Element, onChange: (visible: boolean) => void): () => void {
  const doc = host.ownerDocument;
  const Observer = doc?.defaultView?.IntersectionObserver;
  let intersecting = !Observer;
  let last: boolean | undefined;
  let disposed = false;

  function update() {
    const visible = intersecting && !doc?.hidden;
    if (disposed || visible === last) return;
    last = visible;
    onChange(visible);
  }

  const observer = Observer && new Observer(entries => {
    const latest = entries.at(-1);
    if (!latest) return;
    intersecting = latest.isIntersecting;
    update();
  });
  observer?.observe(host);
  doc?.addEventListener?.('visibilitychange', update);
  update();

  return () => {
    disposed = true;
    observer?.disconnect();
    doc?.removeEventListener?.('visibilitychange', update);
  };
}
