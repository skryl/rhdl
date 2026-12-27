import test from 'node:test';
import assert from 'node:assert/strict';
import { buildMirbCommand, buildMirbSessionReplaySource } from '../../../../app/components/terminal/lib/mirb_source';

test('mirb reads long multiline programs as UTF-8 bytes outside the console line', () => {
  const program = `# ${'π'.repeat(5000)}\nwidth = 8\n"bits=#{width}"\n`;
  const bytes = buildMirbCommand(program, 'DONE');
  const newline = bytes.indexOf(10);
  assert.ok(newline > 0 && newline <= 1022);
  const command = new TextDecoder().decode(bytes.subarray(0, newline));
  const payload = bytes.subarray(newline + 1);
  assert.ok(command.includes(`STDIN.read(${payload.byteLength})`));
  assert.deepEqual(payload, new TextEncoder().encode(program));
});

test('session replay defers interpolation until the line runs in its Ruby binding', () => {
  const replay = buildMirbSessionReplaySource(['width = 8', '"bits=#{width}"', '"#@q #$flag"']);
  assert.ok(replay.includes(String.raw`["width = 8","\"bits=\#{width}\"","\"\#@q \#$flag\""]`));
});
