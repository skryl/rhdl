import test from 'node:test';
import assert from 'node:assert/strict';
import { validateGameBoyCartridge } from '../../../../app/components/gameboy/lib/session';

test('rejects incompatible or incomplete cartridges before replacing the running game', () => {
  const image = new Uint8Array(32768);
  assert.doesNotThrow(() => validateGameBoyCartridge(image));
  image[0x143] = 0xc0;
  assert.throws(() => validateGameBoyCartridge(image), /Color/);
  image[0x143] = 0x80;
  image[0x147] = 0x19;
  assert.throws(() => validateGameBoyCartridge(image), /MBC1/);
  image[0x147] = 1;
  image[0x148] = 2;
  assert.throws(() => validateGameBoyCartridge(image), /128 KiB/);
  image[0x148] = 0;
  assert.doesNotThrow(() => validateGameBoyCartridge(image));
  assert.throws(() => validateGameBoyCartridge(image.subarray(0, 2)), /header/);
  assert.throws(() => validateGameBoyCartridge(new Uint8Array(0x200001)), /2 MiB/);
});
