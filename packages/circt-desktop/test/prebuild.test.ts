import { test } from 'bun:test';
import assert from 'node:assert/strict';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';

function runPrebuild(override: boolean, broken: boolean) {
  const root = mkdtempSync(join(tmpdir(), 'circt-desktop-'));
  try {
    const desktop = join(root, 'circt-desktop');
    const web = join(root, override ? 'external web' : 'circt-web');
    const dest = join(desktop, 'src/simulator/index.html');
    mkdirSync(join(desktop, 'scripts'), { recursive: true });
    mkdirSync(join(desktop, 'src/simulator'), { recursive: true });
    mkdirSync(join(web, 'dist'), { recursive: true });
    copyFileSync(join(import.meta.dir, '../scripts/prebuild.ts'), join(desktop, 'scripts/prebuild.ts'));
    writeFileSync(dest, 'existing');
    // A standalone desktop checkout must accept a web sibling with only
    // these two commands. A successful build alone is insufficient.
    writeFileSync(join(web, 'package.json'), JSON.stringify({
      scripts: { 'verify:bundle': 'bun verify.ts', 'build:prod': 'bun build.ts' }
    }));
    writeFileSync(join(web, 'verify.ts'), `
      if (process.argv[2] !== '--desktop') process.exit(1);
      const html = Bun.file('dist/index.html');
      if (!await html.exists() || await html.text() !== 'valid') process.exit(1);
    `);
    writeFileSync(join(web, 'build.ts'), `await Bun.write('dist/index.html', '${broken ? 'bad' : 'valid'}');`);
    const result = spawnSync(process.execPath, ['scripts/prebuild.ts'], {
      cwd: desktop,
      env: { ...process.env, CIRCT_WEB_ROOT: override ? web : '' },
      encoding: 'utf8'
    });
    assert.equal(result.status, broken ? 1 : 0, result.stderr);
    assert.equal(readFileSync(dest, 'utf8'), broken ? 'existing' : 'valid');
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

test('desktop rebuilds a missing web bundle from a sibling checkout', () => runPrebuild(false, false));
test('desktop accepts an explicit web project root', () => runPrebuild(true, false));
test('failed verification keeps the last good desktop bundle', () => runPrebuild(true, true));
