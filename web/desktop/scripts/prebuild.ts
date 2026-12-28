/**
 * Electrobun prebuild script for RHDL Desktop.
 *
 * Syncs the bundled web simulator from web/dist/ into src/simulator/
 * so that Electrobun's build.copy can package them into the
 * views://simulator/ namespace.
 *
 * Expects `bun run build:prod` to have been run in web/ first (the Bun
 * bundler produces dist/index.html + dist/main.*.js + dist/assets/).
 *
 * Run automatically by Electrobun via the `scripts.preBuild` config hook.
 */

import { existsSync, mkdirSync, cpSync, rmSync, readdirSync, readFileSync } from "node:fs";
import { resolve, dirname } from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { GENERATED_RUNNER_PRESETS } from "../../app/components/runner/config/generated_presets";
import { hasBundledEntry, hasBundledSimulators, hasBundledPlan, hasBundledCheckpoints, hasBundledDefaults } from "./bundled_simulators";

const desktopDir = dirname(dirname(fileURLToPath(import.meta.url)));
const webDir = resolve(desktopDir, "..");
const distDir = resolve(webDir, "dist");
const destDir = resolve(desktopDir, "src", "simulator");
// Use the checked-in stamp. The copy in dist/ could itself be stale.
const { inputs, outputs } = JSON.parse(readFileSync(resolve(webDir, "assets/pkg/.web_build_stamp"), "utf8"));

const requiredDistPaths = [
  "index.html",
  "coi-serviceworker.js",
  "assets",
  "assets/pkg/mruby.js",
  "assets/pkg/mruby.wasm",
  "assets/pkg/mirb.js",
  "assets/pkg/mirb.wasm",
  "assets/pkg/mirb_worker.js",
  "assets/pkg/vimwasm.js",
  "assets/pkg/vim.js",
  "assets/pkg/vim.wasm",
  "assets/pkg/vim.data",
  "assets/pkg/ghostty-web.js",
  "assets/pkg/ghostty-vt.wasm",
  "assets/pkg/__vite-browser-external-2447137e.js",
  "assets/fixtures/riscv/software/bin/linux_bootstrap.bin",
];

const hasRequiredDist = (): boolean => {
  if (!requiredDistPaths.every(path => existsSync(resolve(distDir, path)))) return false;
  for (const preset of Object.values(GENERATED_RUNNER_PRESETS)) {
    if (!hasBundledDefaults(webDir, distDir, preset)) {
      console.warn(`[prebuild] Missing or stale startup files for ${preset.id}`);
      return false;
    }
    if (!hasBundledPlan(distDir, preset, inputs, outputs)) {
      console.warn(`[prebuild] Missing or stale hardware model for ${preset.id}`);
      return false;
    }
  }
  if (!hasBundledCheckpoints(webDir, distDir, GENERATED_RUNNER_PRESETS.gameboy.simIrPath)) {
    console.warn("[prebuild] Invalid Game Boy checkpoint set");
    return false;
  }
  return hasBundledEntry(distDir) && hasBundledSimulators(resolve(distDir, "assets/pkg"), outputs);
};

if (!existsSync(distDir) || !hasRequiredDist()) {
  console.warn("[prebuild] web/dist/ is missing, incomplete or stale. Running `bun run build:prod` in web/ ...");
  const bunBinary = process.argv[0] || "bun";
  const buildResult = spawnSync(bunBinary, ["run", "build:prod"], {
    cwd: webDir,
    stdio: "inherit",
  });

  if (buildResult.status !== 0 || !existsSync(distDir) || !hasRequiredDist()) {
    console.error("[prebuild] ERROR: Incomplete or stale web/dist/ after `bun run build:prod`.");
    console.error("[prebuild] Verify the source assets with `bundle exec rake web:check`.");
    process.exit(1);
  }
}

console.log("[prebuild] Syncing bundled web simulator into src/simulator/");
console.log(`[prebuild]   from: ${distDir}`);
console.log(`[prebuild]   to:   ${destDir}`);

// Clean destination
if (existsSync(destDir)) {
  rmSync(destDir, { recursive: true, force: true });
}
mkdirSync(destDir, { recursive: true });

// Copy entire dist/ contents into src/simulator/
cpSync(distDir, destDir, { recursive: true });

const items = readdirSync(destDir);
console.log(`[prebuild] Synced ${items.length} items: ${items.join(", ")}`);
console.log("[prebuild] Done.");
