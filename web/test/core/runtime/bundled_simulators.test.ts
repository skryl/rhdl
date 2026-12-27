import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { hasBundledSimulators } from '../../../desktop/scripts/bundled_simulators';

test('desktop prebuild requires every stamped binary and both simulation and rendering workers', t => {
  const pkg = mkdtempSync(join(tmpdir(), 'rhdl-simulators-'));
  t.after(() => rmSync(pkg, { recursive: true, force: true }));
  const hash = createHash('sha256').update('current').digest('hex');
  const outputs = { 'ir_interpreter.wasm': hash, 'riscv_verilator.wasm': hash };
  const names = [...Object.keys(outputs), 'simulation_worker.js', 'gameboy_worker.js',
    'schematic_render_worker.js', 'elk-worker.min.js'];
  for (const name of names) writeFileSync(join(pkg, name), 'current');
  assert.ok(hasBundledSimulators(pkg, outputs));
  assert.equal(hasBundledSimulators(pkg, {}), false);
  for (const name of names) {
    unlinkSync(join(pkg, name));
    assert.equal(hasBundledSimulators(pkg, outputs), false, name);
    writeFileSync(join(pkg, name), 'current');
  }
  writeFileSync(join(pkg, 'riscv_verilator.wasm'), 'stale');
  assert.equal(hasBundledSimulators(pkg, outputs), false);
});
