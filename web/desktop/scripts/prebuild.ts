/**
 * Electrobun prebuild script for RHDL Desktop.
 *
 * Syncs the bundled web simulator from web/dist/ into src/simulator/
 * so that Electrobun's build.copy can package them into the
 * views://simulator/ namespace.
 *
 * Expects `bun run build` to have been run in web/ first (the Bun
 * bundler produces dist/index.html + dist/main.*.js + dist/assets/).
 *
 * Run automatically by Electrobun via the `scripts.preBuild` config hook.
 */

import { createHash } from "node:crypto";
import { existsSync, mkdirSync, cpSync, rmSync, readdirSync, readFileSync } from "node:fs";
import { resolve, dirname } from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { hasBundledSimulators } from "./bundled_simulators";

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
  "assets/pkg/mrub*.{js,wasm}",
  "assets/pkg/vimwasm.js",
  "assets/pkg/vim.js",
  "assets/pkg/vim.wasm",
  "assets/pkg/vim.data",
  "assets/pkg/ghostty-web.js",
  "assets/pkg/ghostty-vt.wasm",
  "assets/pkg/__vite-browser-external-2447137e.js",
  "assets/fixtures/apple2/ir/apple2.json",
  "assets/fixtures/apple2/ir/apple2.rhdp",
  "assets/fixtures/cpu/ir/cpu_lib_hdl.json",
  "assets/fixtures/cpu/ir/cpu_lib_hdl.rhdp",
  "assets/fixtures/mos6502/ir/mos6502.json",
  "assets/fixtures/mos6502/ir/mos6502.rhdp",
  "assets/fixtures/gameboy/ir/gameboy.json",
  "assets/fixtures/gameboy/ir/gameboy.rhdp",
  "assets/fixtures/gameboy/roms/dmg_boot.bin",
  "assets/fixtures/gameboy/roms/pop.gb",
  "assets/fixtures/gameboy/roms/pop.checkpoints",
  "assets/fixtures/gameboy/roms/pop.arcilator.checkpoints",
  "assets/fixtures/gameboy/roms/pop.verilator.checkpoints",
  "assets/fixtures/riscv/ir/riscv.json",
  "assets/fixtures/riscv/ir/riscv.rhdp",
  "assets/fixtures/riscv/software/bin/linux_bootstrap.bin",
];

const hasRequiredDist = (): boolean => {
  for (const relativePath of requiredDistPaths) {
    if (relativePath.includes("*")) {
      const fileDir = resolve(distDir, "assets", "pkg");
      if (!existsSync(fileDir)) {
        return false;
      }
      const files = readdirSync(fileDir, { withFileTypes: true }).filter(
        (entry) => entry.isFile() && entry.name.startsWith("mruby."),
      );
      if (files.length === 0) {
        return false;
      }
      continue;
    }

    if (!existsSync(resolve(distDir, relativePath))) {
      return false;
    }
  }

  for (const path of requiredDistPaths.filter(path => path.endsWith(".rhdp"))) {
    const digest = createHash("sha256").update(readFileSync(resolve(distDir, path))).digest("hex");
    const runner = path.split("/")[2];
    if (inputs["design/" + runner] !== digest) return false;
  }
  const bundleFiles = readdirSync(distDir, { withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => entry.name);
  const hasBundle = bundleFiles.some((name) => /^main\.[\w-]+\.(js|mjs)$/.test(name));
  return hasBundle && hasBundledSimulators(resolve(distDir, "assets/pkg"), outputs);
};

if (!existsSync(distDir) || !hasRequiredDist()) {
  console.warn("[prebuild] web/dist/ is missing, incomplete or stale. Running `bun run build` in web/ ...");
  const bunBinary = process.argv[0] || "bun";
  const buildResult = spawnSync(bunBinary, ["run", "build"], {
    cwd: webDir,
    stdio: "inherit",
  });

  if (buildResult.status !== 0 || !existsSync(distDir) || !hasRequiredDist()) {
    console.error("[prebuild] ERROR: Incomplete or stale web/dist/ after `bun run build`.");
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
