import test from 'node:test';
import assert from 'node:assert/strict';
import {
  initializeGameBoy, readGameBoyFrame, setGameBoyButtons
} from '../../../../app/components/gameboy/lib/board';

const boot = new Uint8Array(256).fill(0x31);
const cartridge = new Uint8Array(131072).fill(0x42);

function board() {
  const pins = new Map<string, number>();
  const events: string[] = [];
  const pixels = new Uint8Array(160 * 144);
  const sim: Parameters<typeof initializeGameBoy>[0] = {
    runner_kind: () => 'gameboy',
    reset: () => { events.push('reset'); },
    runner_load_boot_rom(bytes) {
      assert.equal(bytes, boot);
      events.push('boot');
      return true;
    },
    runner_load_rom(bytes) {
      assert.deepEqual(bytes.subarray(0, cartridge.length), cartridge);
      assert.equal(bytes.length, 2 * 1024 * 1024);
      assert.equal(bytes[cartridge.length], 0xff);
      assert.equal(bytes.at(-1), 0xff);
      events.push('cartridge');
      return true;
    },
    poke(pin, value) {
      pins.set(pin, value);
      return true;
    },
    runner_run_cycles(dots) {
      events.push('run');
      assert.equal(dots, 1);
      assert.equal(pins.get('reset'), 1);
      assert.equal(pins.get('clk_sys'), 0);
      assert.equal(pins.get('is_gbc'), 0);
      assert.equal(pins.get('is_sgb'), 0);
      assert.equal(pins.get('speedup'), 1);
      assert.equal(pins.get('joystick'), 0xff);
      return { cycles_run: 1, text_dirty: false, key_cleared: false, speaker_toggles: 0 };
    },
    runner_reset_lcd() {
      assert.equal(pins.get('reset'), 0);
      events.push('lcd');
    },
    runner_framebuffer: () => pixels
  };
  return { sim, pins, events, pixels };
}

test('boots the DMG and cartridge on a single reset edge with the joypad released', () => {
  const { sim, events } = board();
  initializeGameBoy(sim, boot, cartridge);
  assert.deepEqual(events, ['reset', 'boot', 'cartridge', 'run', 'lcd']);
});

test('passes each held button and combinations to the active-low joypad', () => {
  const { sim, pins } = board();
  for (const mask of [1, 2, 4, 8, 16, 32, 64, 128, 0x11, 0x84, 0xff, 0]) {
    setGameBoyButtons(sim, mask);
    assert.equal(pins.get('joystick'), 255 - mask);
  }
});

test('returns all raw LCD shades and rejects truncated frames', () => {
  const { sim, pixels } = board();
  pixels.set([0, 1, 2, 3], pixels.length - 4);
  assert.deepEqual(readGameBoyFrame(sim), pixels);
  sim.runner_framebuffer = () => pixels.slice(1);
  assert.throws(() => readGameBoyFrame(sim), /framebuffer/i);
});

test('rejects invalid ROMs, missing board pins and failed runner operations', () => {
  const { sim } = board();
  const start = () => initializeGameBoy(sim, boot, cartridge);
  assert.throws(() => initializeGameBoy(sim, boot.slice(1), cartridge), /boot ROM/i);
  assert.throws(() => initializeGameBoy(sim, boot, new Uint8Array()), /cartridge/i);
  assert.throws(() => initializeGameBoy(sim, boot, new Uint8Array(2 ** 21 + 1)), /cartridge/i);
  assert.throws(() => initializeGameBoy({ ...sim, runner_load_boot_rom: () => false }, boot, cartridge), /boot ROM/i);
  assert.throws(() => initializeGameBoy({ ...sim, runner_load_rom: () => false }, boot, cartridge), /cartridge/i);
  assert.throws(() => initializeGameBoy({ ...sim, runner_run_cycles: () => null }, boot, cartridge), /reset/i);
  sim.poke = pin => pin !== 'speedup';
  assert.throws(start, /speedup/);
  sim.runner_kind = () => 'riscv';
  assert.throws(start, /Game Boy/);
});
