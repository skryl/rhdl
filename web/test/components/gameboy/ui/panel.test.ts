import test from 'node:test';
import assert from 'node:assert/strict';
import { GameBoyPanel, type GameBoyAction } from '../../../../app/components/gameboy/ui/panel';
import type { GameBoySession } from '../../../../app/components/gameboy/lib/session';

function makeBoard() {
  return {
    generation: 1,
    pad: { clear() {} },
    sim: { runner_frame_count: () => 0 }
  } as GameBoySession;
}

function makeHarness() {
  const panel = new GameBoyPanel();
  const board = makeBoard();
  const inserted: string[] = [];
  panel.sync(board, true, true);
  function restart() {
    board.generation++;
    panel.sync(board, true, true);
  }
  panel.addEventListener('gameboy-action', event => {
    const action = (event as CustomEvent<GameBoyAction>).detail;
    if (action.kind !== 'insert') return;
    inserted.push(action.name);
    restart();
  });

  function choose(name: string) {
    const read = Promise.withResolvers<ArrayBuffer>();
    const input = { value: name, files: [{ name, size: 32768, arrayBuffer: () => read.promise }] };
    const done = panel['openFile']({ currentTarget: input } as unknown as Event);
    assert.equal(input.value, '');
    return {
      async finish() { read.resolve(new ArrayBuffer(32768)); await done; },
      async fail() { read.reject(new Error(name)); await done; }
    };
  }
  return { panel, inserted, restart, choose };
}

test('a newer cartridge selection wins even when the older read completes first', async () => {
  const { choose, inserted } = makeHarness();
  const first = choose('first.gb');
  const latest = choose('latest.gb');
  await first.finish();
  await latest.finish();
  assert.deepEqual(inserted, ['latest.gb']);
});

test('a late successful read cannot override a newer file error', async () => {
  const { panel, choose, inserted } = makeHarness();
  const first = choose('first.gb');
  await choose('unreadable.gb').fail();
  await first.finish();
  assert.deepEqual(inserted, []);
  assert.match(panel['error'], /unreadable\.gb/);
});

test('errors from an earlier file selection cannot cover the current cartridge', async () => {
  const { panel, choose, inserted } = makeHarness();
  const first = choose('first.gb');
  const latest = choose('latest.gb');
  await first.fail();
  assert.equal(panel['error'], '');
  await latest.finish();
  assert.deepEqual(inserted, ['latest.gb']);
});

test('a board reset invalidates both successful and failed cartridge reads', async () => {
  const { panel, choose, restart, inserted } = makeHarness();
  const stale = choose('stale.gb');
  restart();
  await stale.finish();
  const missing = choose('missing.gb');
  restart();
  await missing.fail();
  assert.deepEqual(inserted, []);
  assert.equal(panel['error'], '');
});

test('switching runners releases the LCD and invalidates reads even if the next board has the same generation', async () => {
  const { panel, choose, inserted } = makeHarness();
  panel['image'] = { data: new Uint8ClampedArray(160 * 144 * 4) } as ImageData;
  const old = choose('old.gb');
  panel.sync(null, false, false);
  assert.equal(panel['board'], null);
  assert.equal(panel['image']?.data.byteLength ?? 0, 0);
  panel.sync(makeBoard(), true, true);
  await old.finish();
  assert.deepEqual(inserted, []);
});

test('each live VBlank updates the LCD and frame counter without rebuilding controls', () => {
  const board = makeBoard();
  let frame = 998;
  const readout = { textContent: '' };
  const drawn: number[] = [];
  const allocations = new Set<Uint8Array>();
  const context = {
    createImageData: () => ({ data: new Uint8ClampedArray(160 * 144 * 4) }),
    putImageData: (image: ImageData) => drawn.push(image.data[1])
  };
  const screen = { getContext: () => context, focus() {} };
  Object.assign(board.sim, {
    runner_frame_count: () => frame,
    runner_framebuffer: (buffer = new Uint8Array(160 * 144)) => {
      allocations.add(buffer);
      return buffer.fill(frame & 3);
    }
  });
  const panel = new GameBoyPanel();
  Object.defineProperty(panel, 'renderRoot', {
    value: { querySelector: (selector: string) => selector === 'canvas' ? screen : readout }
  });
  panel.sync(board, true, true);
  panel['updated']();
  let updates = 0;
  panel.requestUpdate = () => { updates++; };
  for (frame = 999; frame <= 1001; frame++) {
    panel.sync(board, true, true);
    panel.sync(board, true, true);
  }
  assert.equal(updates, 0);
  assert.equal(readout.textContent, 'Frame 1,001');
  assert.deepEqual(drawn, [111, 48, 237, 188]);
  assert.equal(allocations.size, 1, 'Reuse the LCD transfer buffer across repaints');
  panel.sync(board, false, true);
  assert(updates > 0);
});
