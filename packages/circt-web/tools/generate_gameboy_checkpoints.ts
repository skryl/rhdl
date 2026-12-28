// Run "bun web/tools/generate_gameboy_checkpoints.ts <backend> [output]" with the current
// web IR and matching WASM. This takes one continuous cold run of the real board.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { initializeGameBoy, restoreGameBoyCheckpoint, setGameBoyButtons } from '../app/components/gameboy/lib/board';
import {
  captureState, checkScene, packCheckpoints, restoreState, scenes, type GameBoyCheckpoint
} from '../app/components/gameboy/lib/checkpoints';
import { createWasmImportObject } from '../app/components/sim/controllers/runtime_controller';
import { validatePlan } from '../app/components/sim/runtime/execution_plan';
import { WasmIrSimulator } from '../app/components/sim/runtime/wasm_ir_simulator';
import { webRoot as web, workspaceRoot } from './paths';

const fixtures = join(web, 'assets/fixtures/gameboy');
const roms = join(workspaceRoot, 'examples/gameboy/software/roms');
const boot = readFileSync(join(roms, 'dmg_boot.bin'));
const cartridge = readFileSync(join(roms, 'pop.gb'));
const digest = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
assert.equal(digest(boot), '6f07f7c177f1ec528aa6f0965a4b363cf87dd9f70ac61f15acd87164009c9061', 'dmg_boot.bin');
assert.equal(digest(cartridge), 'f0e857de436c5d2abaf56be408b9fe9c2845652227e413e00d5995d19c6be39b', 'pop.gb');
const ir = readFileSync(join(fixtures, 'ir/gameboy.json'), 'utf8');
const plan = readFileSync(join(fixtures, 'ir/gameboy.rhdp'));
validatePlan(plan, JSON.parse(ir).rhdl_model);
const backend = process.argv[2] ?? 'verilator';
assert(['compiler', 'arcilator', 'verilator'].includes(backend), 'Choose compiler, arcilator or verilator');
const binary = backend === 'compiler' ? 'ir_compiler_gameboy' : `gameboy_${backend}`;
const module = new WebAssembly.Module(readFileSync(join(web, `assets/pkg/${binary}.wasm`)));
const newBoard = () => new WasmIrSimulator(new WebAssembly.Instance(module, createWasmImportObject()), ir, backend, 14, plan);
const sim = newBoard();
const replay = newBoard();
let dots = 0;

function advance(target: number) {
  assert(target >= dots);
  while (dots < target) {
    const step = Math.min(target - dots, 1_000_000);
    assert.equal(sim.runner_run_cycles(step)?.cycles_run, step);
    dots += step;
    console.log(`${dots} DMG dots, ${sim.runner_frame_count()} frames, PC=${sim.peek('debug_pc').toString(16)}`);
  }
}

function hold(button: number, start: number, end: number) {
  advance(start);
  setGameBoyButtons(sim, button);
  advance(end);
  setGameBoyButtons(sim, 0);
}

function capture(name: GameBoyCheckpoint) {
  advance(scenes[name].dots);
  checkScene(sim, name);
  const state = captureState(sim);
  initializeGameBoy(replay, boot, cartridge);
  restoreState(replay, state);
  checkScene(replay, name);
  advance(dots + 1024);
  assert.equal(replay.runner_run_cycles(1024)?.cycles_run, 1024);
  assert.equal(digest(captureState(replay)), digest(captureState(sim)), `Diverged after resuming ${name}`);
  console.log('Verified', name, scenes[name].lcd, 'and 1,024 more dots');
  return state;
}

try {
  initializeGameBoy(sim, boot, cartridge);
  initializeGameBoy(replay, boot, cartridge);
  restoreState(replay, captureState(sim)); // check support before starting the long run
  advance(28_049_320);
  assert.equal(digest(sim.runner_framebuffer()), scenes.title.lcd, 'Initial title');
  const title = capture('title');
  // Start on each screen, then hold Right into the New Game door. Same
  // schedule as the hardware gameplay spec in DMG dots, up to the first fall.
  hold(0x80, 32_195_264, 32_757_068);
  hold(0x80, 34_021_092, 34_582_880);
  hold(0x80, 36_338_480, 36_900_272);
  const menu = capture('menu');
  hold(0x01, 39_498_560, 48_908_584);
  advance(51_855_248);
  assert.equal(digest(sim.runner_framebuffer()),
    '90448ccf3add17fcdf778f3bbb0f49c7739eb7b66611f6339cfff9c15304b73a', 'Level 1 entry');
  const level1 = capture('level1');
  const bundle = packCheckpoints(ir, boot, cartridge, { title, menu, level1 });
  for (const name of ['title', 'menu', 'level1'] as const) {
    assert.equal(restoreGameBoyCheckpoint(replay, boot, cartridge, ir, bundle, name), scenes[name].dots);
  }
  const file = backend === 'compiler' ? 'pop.checkpoints' : `pop.${backend}.checkpoints`;
  const output = process.argv[3] ?? join(fixtures, 'roms', file);
  mkdirSync(dirname(output), { recursive: true });
  writeFileSync(output, bundle);
  console.log('Wrote', output, bundle.length, 'bytes');
} finally {
  replay.destroy();
  sim.destroy();
}
