import test from 'node:test';
import assert from 'node:assert/strict';
import { packCheckpoints, restoreState, selectCheckpoint } from '../../../../app/components/gameboy/lib/checkpoints';

const core = '{"top":"handheld"}';
const boot = Uint8Array.of(1, 2);
const cartridge = Uint8Array.of(3, 4);
const states = {
  title: Uint8Array.of(1, 2, 3, 4),
  menu: Uint8Array.of(5, 6, 7, 8),
  level1: Uint8Array.of(9, 10, 11, 12)
};
const bundle = packCheckpoints(core, boot, cartridge, states);

test('each scene selects its own exact state in the same deterministic file', () => {
  assert.deepEqual(bundle, packCheckpoints(core, boot, cartridge, states));
  for (const name of ['title', 'menu', 'level1'] as const) {
    assert.deepEqual(selectCheckpoint(core, boot, cartridge, bundle, name), states[name]);
  }
});

test('a checkpoint requires exactly the core and two ROMs which made it', () => {
  assert.throws(() => selectCheckpoint('different', boot, cartridge, bundle, 'menu'), /core/);
  assert.throws(() => selectCheckpoint(core, boot.slice().reverse(), cartridge, bundle, 'menu'), /boot/);
  assert.throws(() => selectCheckpoint(core, boot, cartridge.slice().reverse(), bundle, 'menu'), /cartridge/);
});

test('rejects a damaged header, state, checksum, truncation or inconsistent scene size', () => {
  for (const position of [0, bundle.length - 36, bundle.length - 1]) {
    const damaged = bundle.slice();
    damaged[position] ^= 1;
    assert.throws(() => selectCheckpoint(core, boot, cartridge, damaged, 'menu'), /checkpoint/i);
  }
  assert.throws(() => selectCheckpoint(core, boot, cartridge, bundle.slice(0, -1), 'menu'), /checkpoint/i);
  const broken = { ...states, menu: new Uint8Array(0) };
  assert.throws(() => packCheckpoints(core, boot, cartridge, broken), /sizes/);
});

test('rejects empty or oversized states before a transfer into WASM', () => {
  const sim = { runnerMemTransfer: () => assert.fail('unexpected transfer') };
  for (const bytes of [new Uint8Array(), new Uint8Array(256 * 1024 + 1)]) {
    assert.throws(() => restoreState(sim, bytes), /Invalid Game Boy checkpoint state/);
    const oversized = { title: bytes, menu: bytes, level1: bytes };
    assert.throws(() => packCheckpoints(core, boot, cartridge, oversized), /sizes/);
  }
});
