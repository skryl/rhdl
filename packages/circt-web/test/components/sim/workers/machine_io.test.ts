import test from 'node:test';
import assert from 'node:assert/strict';
import { readMemoryWindow, screenLayout, writeMappedKey } from '../../../../app/components/sim/services/machine_io';

test('debugger windows wrap exactly at the end of a 32-bit memory space', () => {
  const calls: number[][] = [];
  const bytes = readMemoryWindow((addr, count) => {
    calls.push([addr, count]);
    return Uint8Array.from({ length: count }, (_, i) => (addr + i) & 0xff);
  }, 0xfffffffd, 7, 0x100000000);
  assert.deepEqual(calls, [[0xfffffffd, 3], [0, 4]]);
  assert.deepEqual(Array.from(bytes), [253, 254, 255, 0, 1, 2, 3]);
});

test('Apple II interleaved text reads the entire mapped page, including the last row', () => {
  const layout = screenLayout({}, 'apple2');
  assert.equal(layout.dumpStart, 0x400);
  assert.equal(layout.dumpLength, 0x400);
  const interleaved = screenLayout({ start: 0x400, width: 40, height: 24, rowStride: 128, rowLayout: 'apple2' }, 'apple2');
  assert.equal(interleaved.dumpLength, 0x400, 'the Apple II text page ends at $07FF');
  assert.equal(screenLayout({ start: 0, width: 10, height: 6, rowStride: 16 }, 'text').dumpLength, 96);
});

test('one keyboard command writes data, strobe and clear in order', () => {
  const writes: number[][] = [];
  writeMappedKey((addr, byte) => writes.push([addr, byte]), {
    dataAddr: 0x10, strobeAddr: 0x11, strobeValue: 0xfe, strobeClearValue: 0
  }, 65);
  assert.deepEqual(writes, [[16, 65], [17, 254], [17, 0]]);
});
