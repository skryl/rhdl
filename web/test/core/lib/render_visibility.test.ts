import test from 'node:test';
import assert from 'node:assert/strict';
import { observeRenderVisibility } from '../../../app/core/lib/render_visibility';

test('only changes in panel and document visibility start or stop a renderer', () => {
  let emit!: (...visible: boolean[]) => void;
  let disconnected = false;
  class Observer {
    constructor(callback: (entries: { isIntersecting: boolean }[]) => void) {
      emit = (...values) => callback(values.map(isIntersecting => ({ isIntersecting })));
    }
    observe(host: Element) { assert.equal(host, panel); }
    disconnect() { disconnected = true; }
  }
  const doc = Object.assign(new EventTarget(), {
    hidden: false, defaultView: { IntersectionObserver: Observer }
  });
  const panel = { ownerDocument: doc } as unknown as Element;
  const changes: boolean[] = [];
  const dispose = observeRenderVisibility(panel, visible => changes.push(visible));
  emit(false);
  emit(true);
  emit(true);
  doc.hidden = true;
  doc.dispatchEvent(new Event('visibilitychange'));
  emit(false, true);
  doc.hidden = false;
  doc.dispatchEvent(new Event('visibilitychange'));
  emit(true, false);
  dispose();
  emit(true);
  doc.dispatchEvent(new Event('visibilitychange'));
  assert.equal(disconnected, true);
  assert.deepEqual(changes, [false, true, false, true, false]);
});

test('hosts without intersection observation remain usable', () => {
  const host = { ownerDocument: new EventTarget() } as unknown as Element;
  const changes: boolean[] = [];
  observeRenderVisibility(host, visible => changes.push(visible))();
  assert.deepEqual(changes, [true]);
});
