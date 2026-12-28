import { sha256 } from '@noble/hashes/sha2.js';
import { bytesToHex, concatBytes } from '@noble/hashes/utils.js';
import type { WasmIrSimulator } from '../../sim/runtime/wasm_ir_simulator';

// VBlank samples from the cold replay in spec/examples/gameboy/import/gameplay_spec.rb.
// On the title screen, wait until the game is ready to poll Start. Stop driving
// the pad after the New Game door and let the Prince land before saving Level 1.
export const scenes = {
  title: {
    dots: 31_911_640, frame: 439, pc: 0x0214,
    lcd: 'cc9cc4b155b4d2727ff74a2bd564deb04bd0a87cf85664ed2da634cbdc3595f1'
  },
  menu: {
    dots: 39_425_600, frame: 546, pc: 0x1167,
    lcd: '0afa261ca0572214437069d77d5c2013a15a18392043c9087a274fad1ebc843c'
  },
  level1: {
    dots: 57_332_728, frame: 801, pc: 0x108a,
    lcd: '28edd50eda6a694d1b2768939910b83248235b6e85f3a663efaab94d96ab5403'
  }
} as const;

export type GameBoyCheckpoint = keyof typeof scenes;
const order: GameBoyCheckpoint[] = ['title', 'menu', 'level1'];
const encoder = new TextEncoder();
const version = encoder.encode('RHDLGB02');
const stateSpace = 11; // RUNNER_MEM_SPACE_GAMEBOY_CHECKPOINT
const maxState = 256 * 1024;
const digestSize = sha256.outputLen;

export function checkScene(sim: WasmIrSimulator, name: GameBoyCheckpoint): void {
  const scene = scenes[name];
  const pc = sim.peek('debug_pc');
  const frame = sim.runner_frame_count();
  const ly = sim.runner_get_v_cnt();
  const lcd = bytesToHex(sha256(sim.runner_framebuffer()));
  if (pc !== scene.pc || frame !== scene.frame || ly !== 148 || lcd !== scene.lcd ||
      sim.peek('speedup') !== 1 || sim.peek('reset') !== 0 || sim.peek('joystick') !== 0xff) {
    throw new Error(`Unexpected Game Boy state for ${name} at dot ${scene.dots}: ` +
      `frame ${frame}, LY ${ly}, PC $${pc.toString(16)}, LCD SHA-256 ${lcd}`);
  }
}

export function captureState(sim: WasmIrSimulator, reuse?: Uint8Array): Uint8Array {
  const bytes = sim.runnerMemRead(stateSpace, 0, maxState, 0, reuse);
  if (!bytes.length) throw new Error('This Game Boy backend cannot save checkpoints');
  return bytes;
}

export function restoreState(sim: Pick<WasmIrSimulator, 'runnerMemTransfer'>, bytes: Uint8Array): void {
  // The runner accepts only a complete state through RUNNER_MEM_OP_LOAD.
  if (!bytes.length || bytes.length > maxState || sim.runnerMemTransfer(0, stateSpace, 0, bytes) !== bytes.length) {
    throw new Error('Invalid Game Boy checkpoint state');
  }
}

function header(ir: string, boot: Uint8Array, cartridge: Uint8Array): Uint8Array {
  return concatBytes(version, sha256(encoder.encode(ir)), sha256(boot), sha256(cartridge));
}

// Version, SHA-256 of each input, three equal-sized hardware states in
// chronological order and the SHA-256 of all preceding bytes.
export function packCheckpoints(
  ir: string, boot: Uint8Array, cartridge: Uint8Array, states: Record<GameBoyCheckpoint, Uint8Array>
): Uint8Array {
  const size = states.title.length;
  if (!size || size > maxState || order.some(name => states[name].length !== size)) {
    throw new Error('Inconsistent Game Boy checkpoint sizes');
  }
  const data = concatBytes(header(ir, boot, cartridge), ...order.map(name => states[name]));
  return concatBytes(data, sha256(data));
}

export function selectCheckpoint(
  ir: string, boot: Uint8Array, cartridge: Uint8Array, bundle: Uint8Array, name: GameBoyCheckpoint
): Uint8Array {
  const index = order.indexOf(name);
  const expected = header(ir, boot, cartridge);
  const size = (bundle.length - expected.length - digestSize) / order.length;
  if (index < 0 || !Number.isInteger(size) || size <= 0 || size > maxState ||
      !expected.every((byte, offset) => bundle[offset] === byte)) {
    throw new Error('Game Boy checkpoint does not match this core, boot ROM or cartridge');
  }
  const checksum = bundle.subarray(-digestSize);
  if (!sha256(bundle.subarray(0, -digestSize)).every((byte, offset) => checksum[offset] === byte)) {
    throw new Error('Corrupt Game Boy checkpoint bundle');
  }
  const offset = expected.length + index * size;
  return bundle.subarray(offset, offset + size);
}
