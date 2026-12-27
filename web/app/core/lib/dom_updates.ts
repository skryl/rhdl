// Reassigning reflected attributes or textContent can invalidate layout even
// when the value hasn't changed. Compare the live control on each refresh.
export function setDomProperty<T extends object, K extends keyof T>(node: T | null | undefined, key: K, value: T[K]) {
  if (node && node[key] !== value) node[key] = value;
}
