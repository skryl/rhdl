import { spawn } from 'node:child_process';

export const RELEASE = 'firtool-1.143.0';
export class InvalidModule extends Error {}

function run(args, input) {
  return new Promise((resolve, reject) => {
    const tool = spawn('circt-opt', args, { stdio: 'pipe' });
    const stdout = [];
    const stderr = [];
    let inputError;
    tool.on('error', reject);
    tool.stdin.on('error', err => { inputError = err; });
    tool.stdout.on('error', reject);
    tool.stderr.on('error', reject);
    tool.stdout.on('data', chunk => stdout.push(chunk));
    tool.stderr.on('data', chunk => stderr.push(chunk));
    tool.once('close', (code, signal) => {
      if (signal) return reject(new Error('circt-opt terminated by ' + signal));
      if (code === 0 && inputError) return reject(inputError);
      resolve({ code, bytes: Buffer.concat(stdout), diagnostic: Buffer.concat(stderr).toString().trim() });
    });
    tool.stdin.end(input);
  });
}

export async function compileMLIR(module) {
  if (typeof module !== 'string' && !(module instanceof Uint8Array)) {
    throw new TypeError('expected MLIR text or bytes');
  }
  const info = await run(['--version']);
  const version = /^CIRCT\s+(\S+)/m.exec(info.bytes.toString())?.[1];
  if (info.code !== 0 || !(version === RELEASE || version?.startsWith(RELEASE + '-'))) {
    throw new Error('circt-opt from ' + RELEASE + ' is required');
  }
  const out = await run(['--mlir-disable-threading', '--emit-bytecode'], module);
  if (out.code !== 0) throw new InvalidModule(out.diagnostic || 'circt-opt failed');
  if (!out.bytes.subarray(0, 4).equals(Buffer.from([0x4d, 0x4c, 0xef, 0x52]))) {
    throw new Error('missing MLIR bytecode signature');
  }
  return out.bytes;
}

export async function verify(module) {
  await compileMLIR(module);
}
