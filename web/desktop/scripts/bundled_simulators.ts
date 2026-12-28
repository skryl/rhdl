import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { basename, resolve } from "node:path";
import { selectCheckpoint } from "../../app/components/gameboy/lib/checkpoints";
import { validatePlan, type SimulatorBinding } from "../../app/components/sim/runtime/execution_plan";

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
