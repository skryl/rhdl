import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, rmSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { hasBundledEntry, hasBundledSimulators, hasBundledCheckpoints, hasBundledPlan } from '../../../desktop/scripts/bundled_simulators';
import { packCheckpoints } from '../../../app/components/gameboy/lib/checkpoints';

test('desktop uses the main bundle referenced by index even when an older hash remains', t => {
  const dist = mkdtempSync(join(tmpdir(), 'rhdl-entry-'));
  t.after(() => rmSync(dist, { recursive: true, force: true }));
  const entry = '<script type="module" src="./main.current.js"></script>';
  writeFileSync(join(dist, 'main.old.js'), 'old');
  writeFileSync(join(dist, 'index.html'), entry);
  assert.equal(hasBundledEntry(dist), false);
  writeFileSync(join(dist, 'main.current.js'), '');
  assert.equal(hasBundledEntry(dist), false);
  writeFileSync(join(dist, 'main.current.js'), 'current');
  assert.ok(hasBundledEntry(dist));
  writeFileSync(join(dist, 'index.html'), entry + entry);
  assert.equal(hasBundledEntry(dist), false);
});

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
    writeFileSync(join(pkg, name), '');
    assert.equal(hasBundledSimulators(pkg, outputs), false, name);
    writeFileSync(join(pkg, name), 'current');
  }
  writeFileSync(join(pkg, 'riscv_verilator.wasm'), 'stale');
  assert.equal(hasBundledSimulators(pkg, outputs), false);
});
test('desktop checks the exact plan and bindings for each preset sharing a model', t => {
  const dist = mkdtempSync(join(tmpdir(), 'rhdl-plans-'));
  t.after(() => rmSync(dist, { recursive: true, force: true }));
  const header = Buffer.alloc(44);
  header.write('RHDP');
  header.writeUInt32LE(1, 4);
  const plan = Buffer.concat([header, createHash('sha256').update(header).digest()]);
  const digest = createHash('sha256').update(plan).digest('hex');
  const inputs = { 'design/riscv': digest };
  const outputs = { 'cpu.wasm': 'binary-hash' };
  const binding = { path: './assets/pkg/cpu.wasm', model_id: header.subarray(12).toString('hex'), sha256: 'binary-hash' };
  const model = {
    model_id: binding.model_id, abi: 1, target: 'wasm32-unknown-unknown', profile: 'hw-comb-seq-1', sha256: digest
  };
  const check = (id: string) => hasBundledPlan(dist, {
    simIrPath: `./${id}.json`, simulators: { compiler: binding }
  }, inputs, outputs);

  for (const id of ['riscv', 'riscv_linux']) {
    writeFileSync(join(dist, `${id}.rhdp`), plan);
    writeFileSync(join(dist, `${id}.json`), JSON.stringify({ rhdl_model: { ...model, path: `./${id}.rhdp` } }));
    assert.ok(check(id));
  }
  writeFileSync(join(dist, 'riscv_linux.json'), JSON.stringify({
    rhdl_model: { ...model, path: './riscv_linux.rhdp', model_id: 'old' }
  }));
  assert.equal(check('riscv_linux'), false);
  assert.ok(check('riscv'));
  outputs['cpu.wasm'] = 'changed';
  assert.equal(check('riscv'), false);
  outputs['cpu.wasm'] = 'binary-hash';
  writeFileSync(join(dist, 'riscv.rhdp'), 'swapped');
  assert.equal(check('riscv'), false);
});

test('desktop rejects a swapped checkpoint or a changed boot ROM even if the plans match', t => {
  const web = mkdtempSync(join(tmpdir(), 'rhdl-checkpoints-'));
  const dist = join(web, 'dist');
  t.after(() => rmSync(web, { recursive: true, force: true }));
  const roms = 'assets/fixtures/gameboy/roms';
  const state = (n: number) => Uint8Array.of(n);
  const boot = state(8);
  const cart = state(9);
  const names = ['pop.checkpoints', 'pop.arcilator.checkpoints', 'pop.verilator.checkpoints'];
  const bundles = names.map((_, i) => packCheckpoints('core', boot, cart, {
    title: state(0), menu: state(i), level1: state(2)
  }));
  for (const dir of [web, dist]) {
    mkdirSync(join(dir, roms), { recursive: true });
    writeFileSync(join(dir, roms, 'dmg_boot.bin'), boot);
    writeFileSync(join(dir, roms, 'pop.gb'), cart);
    names.forEach((name, i) => writeFileSync(join(dir, roms, name), bundles[i]));
  }
  writeFileSync(join(dist, 'board.json'), 'core');
  const valid = () => hasBundledCheckpoints(web, dist, 'board.json');
  assert.ok(valid());
  for (const [name, bytes] of [['dmg_boot.bin', boot], ['pop.gb', cart]] as const) {
    writeFileSync(join(web, roms, name), state(1));
    assert.equal(valid(), false, name);
    writeFileSync(join(web, roms, name), bytes);
    assert.ok(valid());
  }
  writeFileSync(join(dist, roms, names[1]), bundles[0]);
  assert.equal(valid(), false);
  writeFileSync(join(dist, roms, names[1]), bundles[1]);
  assert.ok(valid());
  writeFileSync(join(dist, roms, 'dmg_boot.bin'), state(1));
  assert.equal(valid(), false);
});
