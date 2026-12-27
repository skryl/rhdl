// Reassigning reflected attributes or textContent can invalidate layout even
// when the value hasn't changed. Compare the live control on each refresh.
export function setDomProperty<T extends object, K extends keyof T>(node: T | null | undefined, key: K, value: T[K]) {
  if (node && node[key] !== value) node[key] = value;
}

// A changing counter should update its single text node in place. Replacing
// the node with textContent makes Chromium recalculate styles on every frame.
export function setReadoutText(node: Element | null | undefined, text: string) {
  const child = node?.firstChild;
  if (text && child?.nodeType === 3 && !child.nextSibling) {
    if (child.nodeValue !== text) child.nodeValue = text;
  } else {
    setDomProperty(node, 'textContent', text);
  }
}
