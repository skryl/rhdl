import { createHash } from "node:crypto";
import { existsSync, readFileSync, statSync } from "node:fs";
import { basename, resolve } from "node:path";
import { selectCheckpoint } from "../app/components/gameboy/lib/checkpoints";
import { validatePlan, type SimulatorBinding } from "../app/components/sim/runtime/execution_plan";

function nonEmptyFile(path: string): boolean {
  const stat = statSync(path, { throwIfNoEntry: false });
  return stat !== undefined && stat.isFile() && stat.size > 0;
}

// The web-only build can omit the optional Ruby terminal entirely. Desktop
// ships it, and both targets must reject stale or partial terminal bundles.
export function hasBundledTerminal(web: string, dist: string, required: boolean): boolean {
  const files = ["mruby.js", "mruby.wasm", "mirb.js", "mirb.wasm"]
    .map(name => [resolve(web, "assets/pkg", name), resolve(dist, "assets/pkg", name)]);
  if (!required && files.every(pair => pair.every(path => !existsSync(path)))) return true;
  return files.every(([source, bundled]) => nonEmptyFile(source) && nonEmptyFile(bundled) &&
    readFileSync(source).equals(readFileSync(bundled)));
}

export function hasBundledEntry(dist: string): boolean {
  try {
    const html = readFileSync(resolve(dist, "index.html"), "utf8");
    const entries = [...html.matchAll(/<script type="module" src="\.\/(main\.[\w-]+\.m?js)"><\/script>/g)];
    return entries.length === 1 && nonEmptyFile(resolve(dist, entries[0][1]));
  } catch {
    return false;
  }
}

export function hasBundledSimulators(pkg: string, outputs: Record<string, string>): boolean {
  const binaries = Object.entries(outputs);
  if (!binaries.length) return false;
  for (const name of ["simulation_worker.js", "gameboy_worker.js", "schematic_render_worker.js", "elk-worker.min.js"]) {
    if (!nonEmptyFile(resolve(pkg, name))) return false;
  }
  return binaries.every(([name, expected]) => {
    const file = resolve(pkg, name);
    return nonEmptyFile(file) && createHash("sha256").update(readFileSync(file)).digest("hex") === expected;
  });
}

interface StartupFiles {
  id: string;
  romPath?: string;
  defaultBin?: { path: string };
  defaultDisk?: { path: string };
  defaultSrcmap?: { path: string };
  defaultAssets?: readonly { path: string }[];
}

export function hasBundledDefaults(web: string, dist: string, preset: StartupFiles): boolean {
  // web:generate permits a checkout without optional RISC-V software.
  // If present, the packaged copy must still match the generated file.
  function matches(path: string, optional = false) {
    const source = resolve(web, path);
    const bundled = resolve(dist, path);
    if (optional && !existsSync(source)) return !existsSync(bundled);
    return nonEmptyFile(source) && nonEmptyFile(bundled) &&
      readFileSync(source).equals(readFileSync(bundled));
  }

  if (preset.romPath && !matches(preset.romPath)) return false;
  if (preset.defaultBin && !matches(preset.defaultBin.path, preset.id === "riscv")) return false;
  const optional = [preset.defaultDisk, preset.defaultSrcmap, ...(preset.defaultAssets ?? [])];
  return optional.every(file => !file || matches(file.path, true));
}

interface Preset {
  simIrPath: string;
  simulators: Record<string, SimulatorBinding>;
}

// Follow the generated presets. Two runners (RISC-V and RISC-V Linux) can
// share a model while shipping separate descriptors at different paths.
export function hasBundledPlan(
  dist: string, preset: Preset, inputs: Record<string, string>, outputs: Record<string, string>
): boolean {
  try {
    const path = preset.simIrPath.replace(/\.json$/, ".rhdp");
    const { rhdl_model: model } = JSON.parse(readFileSync(resolve(dist, preset.simIrPath), "utf8"));
    if (model?.path !== path) return false;
    const stamped = Object.entries(inputs).some(([key, hash]) => key.startsWith("design/") && hash === model.sha256);
    if (!stamped) return false;

    const id = validatePlan(readFileSync(resolve(dist, path)), model);
    const bindings = Object.values(preset.simulators);
    return bindings.length > 0 && bindings.every(binding => {
      const name = basename(binding.path);
      return binding.model_id === id && binding.path === `./assets/pkg/${name}` && outputs[name] === binding.sha256;
    });
  } catch {
    return false;
  }
}

export function hasBundledCheckpoints(web: string, dist: string, metadata: string): boolean {
  const roms = "assets/fixtures/gameboy/roms";
  try {
    const ir = readFileSync(resolve(dist, metadata), "utf8");
    const boot = readFileSync(resolve(dist, roms, "dmg_boot.bin"));
    const cartridge = readFileSync(resolve(dist, roms, "pop.gb"));
    if (!boot.equals(readFileSync(resolve(web, roms, "dmg_boot.bin"))) ||
        !cartridge.equals(readFileSync(resolve(web, roms, "pop.gb")))) return false;
    for (const file of ["pop.checkpoints", "pop.arcilator.checkpoints", "pop.verilator.checkpoints"]) {
      const bytes = readFileSync(resolve(dist, roms, file));
      // The three layouts share a cartridge and model. Check the exact
      // backend file as well as its hardware and ROM identities.
      if (!bytes.equals(readFileSync(resolve(web, roms, file)))) return false;
      selectCheckpoint(ir, boot, cartridge, bytes, "menu");
    }
    return true;
  } catch {
    return false;
  }
}
