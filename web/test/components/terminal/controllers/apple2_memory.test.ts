import test from 'node:test';
import assert from 'node:assert/strict';
import { handleApple2MemoryCommand } from '../../../../app/components/terminal/controllers/commands/apple2_memory';

test('Game Boy terminal reports actual write results and rejects unsupported memory commands', async () => {
  let resets = 0;
  const runtime = { gameboy: {} as object | null };
  const dom = {
    memoryStatus: { textContent: '' },
    memoryWriteBtn: { click() { dom.memoryStatus.textContent = 'Memory write failed'; } }
  };
  const context = {
    dom, runtime,
    helpers: { setUiInputValueById() {} },
    actions: { resetApple2WithMemoryVectorOverride() { resets++; } }
  };
  const memory = (...tokens: string[]) => handleApple2MemoryCommand({ cmd: 'memory', tokens, context });
  for (const action of ['reset', 'karateka', 'save_dump', 'save_snapshot', 'load_selected', 'load_last']) {
    await assert.rejects(memory(action), /Game Boy/);
  }
  assert.equal(resets, 0);
  assert.equal(await memory('write', '0x0100', '1'), 'Memory write failed');

  runtime.gameboy = null;
  assert.match(await memory('reset'), /reset vector applied/);
  assert.equal(resets, 1);
});
