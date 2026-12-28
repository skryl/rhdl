// Electrobun prebuild hook. Only copy assets accepted by the web package.
import { cpSync, existsSync, mkdirSync, readdirSync, realpathSync, rmSync } from "node:fs";
import { resolve } from "node:path";
import { spawnSync } from "node:child_process";

const desktopDir = resolve(realpathSync(import.meta.dir), "..");
const webDir = resolve(process.env.CIRCT_WEB_ROOT || resolve(desktopDir, "../circt-web"));
const distDir = resolve(webDir, "dist");
const destDir = resolve(desktopDir, "src", "simulator");

function runWebTask(task: "build:prod" | "verify:bundle"): boolean {
  const args = task === "verify:bundle" ? ["run", task, "--desktop"] : ["run", task];
  const result = spawnSync(process.execPath, args, {
    cwd: webDir,
    stdio: "inherit",
  });
  return result.status === 0;
}

if (!existsSync(resolve(webDir, "package.json"))) {
  console.error("[prebuild] Set CIRCT_WEB_ROOT to a checkout of circt-web.");
  process.exit(1);
}
if (!existsSync(distDir) || !runWebTask("verify:bundle")) {
  console.warn("[prebuild] Missing, incomplete or stale web bundle. Rebuilding.");
  if (!runWebTask("build:prod") || !runWebTask("verify:bundle")) {
    console.error("[prebuild] Could not prepare the web simulator. Run bundle exec rake web:mruby web:check from the workspace root.");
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
