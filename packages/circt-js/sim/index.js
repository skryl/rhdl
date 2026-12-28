import { execFile } from 'node:child_process';
import { compileMLIR, RELEASE } from '@circt/core';

function run(args, bytes, timeout) {
  return new Promise((resolve, reject) => {
    let writeError;
    const child = execFile('arcilator', args, {
      timeout, killSignal: 'SIGKILL', maxBuffer: 8 * 1024 * 1024, encoding: 'utf8'
    }, (error, stdout, stderr) => {
      if (error) {
        error.stderr = stderr;
        reject(error);
      } else if (writeError) {
        reject(writeError);
      } else {
        resolve({ stdout, stderr });
      }
    });
    child.stdin.on('error', err => { writeError = err; });
    child.stdin.end(bytes);
  });
}

/** Execute only trusted input. Arcilator compiles and runs native code. */
export async function simulate(input, { entry = 'main', timeoutMs = 30000 } = {}) {
  if (typeof entry !== 'string' || !/^[a-zA-Z_][a-zA-Z0-9_]*$/.test(entry)) {
    throw new TypeError('entry must be a simple function name');
  }
  if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 2147483647) {
    throw new RangeError('timeoutMs must be a positive 32-bit integer');
  }
  const bytes = await compileMLIR(input);
  const info = await run(['--version'], undefined, timeoutMs);
  const version = /^CIRCT\s+(\S+)/m.exec(info.stdout)?.[1];
  if (version !== RELEASE && !version?.startsWith(RELEASE + '-')) {
    throw new Error('arcilator from ' + RELEASE + ' is required');
  }
  const { stdout, stderr } = await run(['--run', '--jit-entry=' + entry, '-'], bytes, timeoutMs);
  const samples = [];
  for (const line of stdout.split(/\r?\n/)) {
    const match = /^(.+?) = ([\da-fA-F]+)$/.exec(line);
    if (match) samples.push({ name: match[1], value: BigInt('0x' + match[2]) });
  }
  return { samples, stdout, stderr };
}
