import { existsSync } from 'node:fs';
import { optionalAssets } from '../integration/browser_test_harness';

export function excludedBrowserTests(level: 'med' | 'full', exists: (path: string) => boolean) {
  const excluded: string[] = [];
  for (const [name, { files, tests, task }] of Object.entries(optionalAssets)) {
    const missing = files.filter(file => !exists(`assets/${file}`) ||
      (level === 'full' && !exists(`dist/assets/${file}`)));
    if (level === 'med' && (name === 'xv6' || missing.length)) {
      excluded.push(...tests);
    } else if (missing.length) {
      throw new Error(`Missing ${missing.join(', ')}. Run bundle exec rake ${task} web:check from the repo root.`);
    }
  }
  if (!exists('dist/index.html')) {
    throw new Error('Missing dist/index.html. Run bundle exec rake web:check from the repo root.');
  }
  return excluded;
}

if (import.meta.main) {
  const [, , level, ...args] = process.argv;
  if (level !== 'med' && level !== 'full') throw new Error('Expected med or full');
  const exclusions = excludedBrowserTests(level, existsSync)
    .map(file => `--path-ignore-patterns=test/integration/${file}`);
  // Let Bun discover the entire tree once, including new suites by default.
  const result = Bun.spawnSync([process.execPath, 'test', 'test/', ...exclusions, ...args], {
    env: {
      ...process.env,
      RHDL_REQUIRE_CHROMIUM: '1',
      ...(level === 'full' ? { RHDL_TEST_DIST_ONLY: '1' } : {})
    },
    stdin: 'inherit', stdout: 'inherit', stderr: 'inherit'
  });
  process.exit(result.exitCode);
}
