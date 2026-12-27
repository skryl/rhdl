import test from 'node:test';
import assert from 'node:assert/strict';

import { LiveVcdParser } from '../../../../app/components/sim/runtime/live_vcd_parser';

test('LiveVcdParser ingests wire declarations and scalar changes', () => {
  const parser = new LiveVcdParser(20);
  parser.ingest('$var wire 1 ! clk $end\n#0\n0!\n#5\n1!\n');

  assert.equal(parser.value('clk'), 1);
  assert.equal(parser.latestTime(), 5);
  assert.deepEqual(parser.series('clk'), [
    { t: 0, v: 0 },
    { t: 5, v: 1 }
  ]);
});

test('LiveVcdParser ingests vector changes and truncates old points', () => {
  const parser = new LiveVcdParser(2);
  parser.ingest('$var wire 8 " data $end\n#1\nb00000001 "\n#2\nb00000010 "\n#3\nb00000011 "\n');

  assert.equal(parser.value('data'), 3);
  assert.equal(parser.series('data').length, 2);
  assert.deepEqual(parser.series('data'), [
    { t: 2, v: 2 },
    { t: 3, v: 3 }
  ]);
});

test('LiveVcdParser preserves both high address bits from the 32-bit simulator ABI', () => {
  const parser = new LiveVcdParser();
  parser.ingest('$var wire 32 ! pc $end\n#0\nb10000000000000000000000000000100 !\n');
  assert.equal(parser.value('pc'), 0x80000004);
  parser.ingest('#1\nb11111111111111111111111111111111 !\n');
  assert.equal(parser.value('pc'), 0xffffffff);
});
