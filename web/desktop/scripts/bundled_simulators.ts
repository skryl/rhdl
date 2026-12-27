import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

export function hasBundledSimulators(pkg: string, outputs: Record<string, string>): boolean {
  const binaries = Object.entries(outputs);
  if (!binaries.length) return false;
  for (const name of ["simulation_worker.js", "gameboy_worker.js", "schematic_render_worker.js", "elk-worker.min.js"]) {
    if (!existsSync(resolve(pkg, name))) return false;
  }
  return binaries.every(([name, expected]) => {
    const file = resolve(pkg, name);
    return existsSync(file) && createHash("sha256").update(readFileSync(file)).digest("hex") === expected;
  });
}
