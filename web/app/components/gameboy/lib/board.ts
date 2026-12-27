import type { WasmIrSimulator } from '../../sim/runtime/wasm_ir_simulator';
import { checkScene, restoreState, scenes, selectCheckpoint, type GameBoyCheckpoint } from './checkpoints';

export type { GameBoyCheckpoint } from './checkpoints';
const cartridgeCapacity = 2 * 1024 * 1024;

type GameBoyBoard = Pick<WasmIrSimulator,
  'runner_kind' | 'reset' | 'runner_load_boot_rom' | 'runner_load_rom' |
  'poke' | 'runner_run_cycles' | 'runner_reset_lcd' | 'runner_framebuffer'
>;

function drive(sim: GameBoyBoard, pin: string, value: number): void {
  if (!sim.poke(pin, value)) {
    throw new Error(`Cannot drive Game Boy input ${pin}`);
  }
}

// The HDL takes active-low levels. Bits 0..7 are Right, Left, Up, Down,
// A, B, Select and Start. The CPU selects a group through register FF00.
export function setGameBoyButtons(sim: GameBoyBoard, pressed: number): void {
  drive(sim, 'joystick', (~pressed) & 0xff);
}

function loadGameBoyMedia(sim: GameBoyBoard, boot: Uint8Array, cartridge: Uint8Array): void {
  if (sim.runner_kind() !== 'gameboy') {
    throw new Error('A Game Boy simulator is required');
  }
  if (boot.length !== 256) {
    throw new Error('The DMG boot ROM must be 256 bytes');
  }
  // The runner accepts partial transfers and has 2 MiB of cartridge storage.
  if (!cartridge.length || cartridge.length > cartridgeCapacity) {
    throw new Error('The Game Boy cartridge must contain between 1 byte and 2 MiB');
  }

  sim.reset();
  if (!sim.runner_load_boot_rom(boot)) throw new Error('Cannot load the DMG boot ROM');
  // Clear banks left by a larger cartridge. The low-level loader also supports
  // incremental writes and by itself overwrites only the supplied range.
  const image = new Uint8Array(cartridgeCapacity).fill(0xff);
  image.set(cartridge);
  if (!sim.runner_load_rom(image)) throw new Error('Cannot load the Game Boy cartridge');
}

export function initializeGameBoy(sim: GameBoyBoard, boot: Uint8Array, cartridge: Uint8Array): void {
  loadGameBoyMedia(sim, boot, cartridge);
  drive(sim, 'clk_sys', 0);
  drive(sim, 'is_gbc', 0);
  drive(sim, 'is_sgb', 0);
  // Match the handwritten native runner. One step is one DMG dot.
  drive(sim, 'speedup', 1);
  setGameBoyButtons(sim, 0);
  drive(sim, 'reset', 1);
  if (sim.runner_run_cycles(1)?.cycles_run !== 1) {
    throw new Error('Game Boy reset did not advance the clock');
  }
  drive(sim, 'reset', 0);
  sim.runner_reset_lcd();
}

export function prepareGameBoyMirror(sim: WasmIrSimulator, boot: Uint8Array, cartridge: Uint8Array) {
  loadGameBoyMedia(sim, boot, cartridge);
  // A fresh Verilator instance must finish its initial combinational
  // evaluation to restore an initialized model. Keep the clock low.
  if (sim.backend.id === 'verilator') sim.evaluate();
}

export function restoreGameBoyCheckpoint(
  sim: WasmIrSimulator, boot: Uint8Array, cartridge: Uint8Array, irJson: string,
  bundle: Uint8Array, checkpoint: GameBoyCheckpoint = 'menu'
): number {
  const state = selectCheckpoint(irJson, boot, cartridge, bundle, checkpoint);
  prepareGameBoyMirror(sim, boot, cartridge);
  restoreState(sim, state);
  checkScene(sim, checkpoint);
  return scenes[checkpoint].dots;
}

export function readGameBoyFrame(sim: GameBoyBoard, reuse?: Uint8Array): Uint8Array {
  const pixels = sim.runner_framebuffer(reuse);
  if (pixels.length !== 160 * 144) {
    throw new Error(`Invalid Game Boy framebuffer length: ${pixels.length}`);
  }
  return pixels;
}
