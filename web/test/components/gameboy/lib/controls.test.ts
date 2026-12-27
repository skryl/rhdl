import test from 'node:test';
import assert from 'node:assert/strict';
import { GameBoyPad, buttonForKey, gameBoySlice } from '../../../../app/components/gameboy/lib/controls';
import { paintGameBoyLcd } from '../../../../app/components/gameboy/lib/lcd';

test('maps the eight controls without stealing unrelated keyboard events', () => {
  const buttons = ['ArrowRight', 'ArrowLeft', 'ArrowUp', 'ArrowDown', 'KeyZ', 'KeyX', 'Backspace', 'Enter'];
  assert.deepEqual(buttons.map(buttonForKey), [1, 2, 4, 8, 16, 32, 64, 128]);
  assert.equal(buttonForKey('ShiftRight'), 64);
  assert.equal(buttonForKey('KeyA'), 16);
  assert.equal(buttonForKey('KeyS'), 32);
  assert.equal(buttonForKey('KeyQ'), 0);
});

test('tracks simultaneous touch, mouse and keyboard sources and releases them independently', () => {
  const levels: number[] = [];
  const pad = new GameBoyPad(mask => levels.push(mask));
  pad.down('ArrowUp', 4);
  pad.down('ArrowUp', 4);
  pad.down('pointer-8', 16);
  pad.down('KeyZ', 16);
  pad.up('pointer-8', false);
  assert.equal(pad.held, 20);
  pad.up('ArrowUp', false);
  assert.equal(pad.held, 16);
  pad.clear();
  assert.deepEqual(levels, [4, 20, 16, 0]);
});

test('catches short taps between title polls and releases long holds immediately', () => {
  const levels: number[] = [];
  const pad = new GameBoyPad(mask => levels.push(mask));
  pad.down('Enter', 128);
  pad.advance(1_000);
  pad.up('Enter', true);
  assert.equal(pad.held, 0);
  pad.down('ArrowDown', 8);
  pad.advance(139_903);
  assert.deepEqual(levels, [128, 136]);
  pad.advance(1);
  assert.deepEqual(levels, [128, 136, 8]);
  pad.advance(1_001);
  pad.up('ArrowDown', true);
  assert.deepEqual(levels, [128, 136, 8, 0]);
});

test('changing direction releases an extended tap without overriding a real chord', () => {
  const levels: number[] = [];
  const pad = new GameBoyPad(mask => levels.push(mask));
  pad.down('ArrowLeft', 2);
  pad.up('ArrowLeft', true);
  pad.down('ArrowRight', 1);
  assert.deepEqual(levels, [2, 1]);
  pad.down('ArrowUp', 4);
  assert.equal(pad.held, 5);
  pad.clear();
  assert.deepEqual(levels, [2, 1, 5, 0]);
});

test('blur, cancellation and paused input release the pins without waiting for a clock', () => {
  const levels: number[] = [];
  const pad = new GameBoyPad(mask => levels.push(mask));
  pad.down('Enter', 128);
  pad.up('Enter', true);
  pad.clear();
  pad.down('pointer-4', 32);
  pad.up('pointer-4', false);
  pad.advance(100_000);
  assert.deepEqual(levels, [128, 0, 32, 0]);
});

test('adapts the number of simulated dots without exceeding the user batch', () => {
  assert.equal(gameBoySlice(256, 48, 20_000), 64);
  assert.equal(gameBoySlice(256, 1, 20_000), 512);
  assert.equal(gameBoySlice(200, 12, 1), 1);
  assert.equal(gameBoySlice(100, 100_000, 10_000), 1);
});

test('converts the first, middle and last LCD pixels to opaque four-shade colors', () => {
  const pixels = new Uint8Array(160 * 144);
  pixels.set([0, 1, 2, 3], 0);
  pixels[160 * 70] = 2;
  pixels[pixels.length - 1] = 3;
  const rgba = new Uint8ClampedArray(160 * 144 * 4);
  paintGameBoyLcd(pixels, rgba);
  const shade = (at: number) => [...rgba.slice(at * 4, at * 4 + 4)];
  assert.deepEqual(shade(160 * 70), shade(2));
  assert.deepEqual(shade(160 * 144 - 1), shade(3));
  assert.deepEqual([0, 1, 2, 3].map(i => shade(i)[3]), [255, 255, 255, 255]);
  const green = [0, 1, 2, 3].map(i => shade(i)[1]);
  assert.ok(green[0] > green[1] && green[1] > green[2] && green[2] > green[3]);
});

test('the four DMG colors keep their RGBA byte order even in an unaligned slice', () => {
  const rgba = new Uint8ClampedArray(18).fill(0x5a);
  paintGameBoyLcd(Uint8Array.of(0, 1, 2, 3), rgba.subarray(1, 17));
  assert.deepEqual([...rgba], [
    0x5a, 221, 237, 167, 255, 153, 188, 112, 255,
    72, 111, 83, 255, 22, 48, 46, 255, 0x5a
  ]);
});
