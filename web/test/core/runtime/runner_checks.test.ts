import test from 'node:test';
import assert from 'node:assert/strict';
import { runChecked, verifyLoad } from '../../../bench/runner_checks';

test('WASM benchmarks reject failed or partial work and stale warmup data', () => {
  const memory = new WebAssembly.Memory({ initial: 1 });
  const report = (n: number) => new DataView(memory.buffer).setUint32(8, n, true);
  const runner = { memory, runner_run: () => { report(100); return 1n; } };
  assert.equal(runChecked(runner, 1, 100, 0).cyclesRun, 100);
  assert.throws(() => runChecked({ memory, runner_run: () => 1 }, 1, 100, 0), /0 of 100/);
  assert.throws(() => runChecked({ memory, runner_run: () => 0n }, 1, 100, 0), /failed/);
  assert.throws(() => runChecked(runner, 1, 101, 0), /100 of 101/);
  assert.throws(() => runChecked(runner, 1, 2 ** 32, 0), /32-bit/);
  assert.throws(() => runChecked({ memory }, 1, 100, 0), /Unsupported/);
  verifyLoad('disk', 16n, 16);
  assert.throws(() => verifyLoad('disk', 0, 0), /disk/);
  assert.throws(() => verifyLoad('disk', 15n, 16), /15 of 16/);
});

test('WASM benchmarks read unsigned counters from the current memory', () => {
  const memory = new WebAssembly.Memory({ initial: 1 });
  const runner_run = () => {
    memory.grow(1);
    new DataView(memory.buffer).setUint32(28, 0x80000000, true);
    return 1;
  };
  assert.equal(runChecked({ memory, runner_run }, 1, 0x80000000, 20).cyclesRun, 0x80000000);
});
