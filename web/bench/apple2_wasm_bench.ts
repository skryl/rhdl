#!/usr/bin/env bun
// Headless Apple II WASM benchmark harness.
//
// Loads a WASM module (arcilator or ir_compiler), initialises the Apple II
// runner, loads ROM + RAM, resets, then runs a batch of cycles and reports
// wall-clock timing as JSON on stdout.
//
// Usage:
//   bun run web/bench/apple2_wasm_bench.ts <wasm_path> <rom_path> <ram_path> <cycles> [plan_path]
//
// The optional plan_path is required for the ir_compiler backend
// (which needs the RHDP plan passed to sim_create).  Arcilator ignores it.

import { readFileSync } from 'node:fs';
import { performance } from 'node:perf_hooks';
import { runChecked, verifyLoad } from './runner_checks';

// --------------- constants mirroring the C ABI ---------------

const RUNNER_MEM_OP_LOAD = 0;

const RUNNER_MEM_SPACE_MAIN = 0;
const RUNNER_MEM_SPACE_ROM  = 1;

const RUNNER_PROBE_KIND = 0;

const SIM_EXEC_RESET        = 5;
const SIM_EXEC_SIGNAL_COUNT = 7;

// --------------- helpers ---------------

// Coerce WASM return value to JS Number (handles BigInt from i64 returns)
function n(v) { return typeof v === 'bigint' ? Number(v) : (v ?? 0); }

function alloc(e, size) {
  return n(e.sim_wasm_alloc(Math.max(1, size)));
}

function dealloc(e, ptr, size) {
  if (ptr) e.sim_wasm_dealloc(ptr, Math.max(1, size));
}

function writeBytes(e, data, ptr) {
  new Uint8Array(e.memory.buffer).set(data, ptr);
}

function createWasiImports(getMemory) {
  function writeU32(ptr, value) {
    const memory = getMemory();
    if (!memory || !ptr) return;
    new DataView(memory.buffer).setUint32(n(ptr), value >>> 0, true);
  }

  function writeU64(ptr, value) {
    const memory = getMemory();
    if (!memory || !ptr) return;
    new DataView(memory.buffer).setBigUint64(n(ptr), BigInt(value), true);
  }

  return {
    proc_exit(code) {
      throw new Error(`WASI proc_exit(${n(code)}) called`);
    },
    clock_time_get(_clockId, _precision, outPtr) {
      // Return realtime in nanoseconds (best effort).
      writeU64(outPtr, BigInt(Date.now()) * 1_000_000n);
      return 0;
    },
    fd_write(_fd, _iovs, _iovsLen, nwrittenPtr) {
      writeU32(nwrittenPtr, 0);
      return 0;
    },
    fd_read(_fd, _iovs, _iovsLen, nreadPtr) {
      writeU32(nreadPtr, 0);
      return 0;
    },
    fd_close(_fd) {
      return 0;
    },
    fd_seek(_fd, _offset, _whence, newOffsetPtr) {
      writeU64(newOffsetPtr, 0n);
      return 0;
    }
  };
}

async function instantiateWasm(wasmBytes) {
  const module = await WebAssembly.compile(wasmBytes);
  const imports = WebAssembly.Module.imports(module);
  const hasWasi = imports.some((entry) => entry.module === 'wasi_snapshot_preview1');
  const hasEnv = imports.some((entry) => entry.module === 'env');

  let instance = null;
  const importObject = {};
  if (hasWasi) {
    importObject.wasi_snapshot_preview1 = createWasiImports(() => instance?.exports?.memory || null);
  }
  if (hasEnv) {
    importObject.env = {
      emscripten_notify_memory_growth(_index) {
        return;
      }
    };
  }

  instance = await WebAssembly.instantiate(module, importObject);
  return instance;
}

// --------------- main ---------------

const [wasmPath, romPath, ramPath, cyclesStr, planPath] = process.argv.slice(2);
if (!wasmPath || !romPath || !ramPath || !cyclesStr) {
  process.stderr.write(
    'Usage: bun run apple2_wasm_bench.ts <wasm> <rom> <ram> <cycles> [plan_path]\n'
  );
  process.exit(1);
}

const cycles = Number(cyclesStr);

const wasmBytes  = readFileSync(wasmPath);
const romData    = readFileSync(romPath);
const ramData    = readFileSync(ramPath);
const model = planPath ? readFileSync(planPath) : new Uint8Array();

const t0 = performance.now();
const instance = await instantiateWasm(wasmBytes);
const e = instance.exports;
if (!e.runner_run) throw new Error('Unsupported WASM benchmark: runner_run with cycle counts is required');
const loadMs = performance.now() - t0;

// Prepare RHDP plan in WASM memory (compiler needs it; arcilator ignores it)
const enc = new TextEncoder();
const modelPtr   = alloc(e, model.length || 1);
if (model.length > 0) writeBytes(e, model, modelPtr);

const errPtr = alloc(e, 4);
new Uint32Array(e.memory.buffer, errPtr, 1)[0] = 0;

// Create sim context.  sub_cycles = 14 for Apple II.
const t1 = performance.now();
const ctx = n(e.sim_create(modelPtr, model.length, 14, errPtr));
if (!ctx) {
  const errWord = new Uint32Array(e.memory.buffer, errPtr, 1)[0];
  let msg = 'sim_create failed';
  if (errWord) {
    const u8 = new Uint8Array(e.memory.buffer);
    let end = errWord;
    while (end < u8.length && u8[end] !== 0) end++;
    msg = new TextDecoder().decode(u8.subarray(errWord, end));
    if (e.sim_free_error) e.sim_free_error(errWord);
  }
  process.stderr.write(`ERROR: ${msg}\n`);
  process.exit(1);
}
dealloc(e, modelPtr, model.length || 1);
dealloc(e, errPtr, 4);

const initMs = performance.now() - t1;

// Verify runner kind
const kind = n(e.runner_probe?.(ctx, RUNNER_PROBE_KIND, 0));
if (kind !== 1) throw new Error('Expected an Apple II WASM runner');

// Load ROM (with patched reset vector → $B82A)
const rom = new Uint8Array(romData);
if (rom.length !== 0x3000) throw new Error('Expected a 12 KiB Apple II ROM');
rom[0x2FFC] = 0x2A;  // low byte
rom[0x2FFD] = 0xB8;  // high byte
const romPtr = alloc(e, rom.length);
writeBytes(e, rom, romPtr);
verifyLoad('Apple II ROM',
  e.runner_mem(ctx, RUNNER_MEM_OP_LOAD, RUNNER_MEM_SPACE_ROM, 0, romPtr, rom.length, 0), rom.length);
dealloc(e, romPtr, rom.length);

// Load RAM (first 48 KB)
const ramLen = Math.min(ramData.length, 48 * 1024);
const ramPtr = alloc(e, ramLen);
writeBytes(e, ramData.subarray(0, ramLen), ramPtr);
verifyLoad('Apple II RAM',
  e.runner_mem(ctx, RUNNER_MEM_OP_LOAD, RUNNER_MEM_SPACE_MAIN, 0, ramPtr, ramLen, 0), ramLen);
dealloc(e, ramPtr, ramLen);

// Reset
const outPtr = alloc(e, 8);
e.sim_exec(ctx, SIM_EXEC_RESET, 0, 0, outPtr, 0);

// Warmup
const resultSize = 20;
const resultPtr  = alloc(e, resultSize);
runChecked(e, ctx, 3, resultPtr);

// Signal count
e.sim_exec(ctx, SIM_EXEC_SIGNAL_COUNT, 0, 0, outPtr, 0);
const signalCount = new Uint32Array(e.memory.buffer, outPtr, 1)[0];

// Benchmark
const { cyclesRun, runMs, speakerToggles } = runChecked(e, ctx, cycles, resultPtr);

// Read PC via sim_signal PEEK on pc_debug
let pc = 0;
{
  const nameStr = 'pc_debug';
  const nameBytes = enc.encode(nameStr);
  const namePtr   = alloc(e, nameBytes.length + 1);
  const u8 = new Uint8Array(e.memory.buffer);
  u8.set(nameBytes, namePtr);
  u8[namePtr + nameBytes.length] = 0;
  const valPtr = alloc(e, 4);
  const hasPC  = n(e.sim_signal(ctx, 2, namePtr, 0, 0, valPtr)); // PEEK
  if (hasPC) pc = new Uint32Array(e.memory.buffer, valPtr, 1)[0];
  dealloc(e, namePtr, nameBytes.length + 1);
  dealloc(e, valPtr, 4);
}

dealloc(e, outPtr, 8);
dealloc(e, resultPtr, resultSize);

e.sim_destroy(ctx);

// Output JSON result
const result = {
  ok: true,
  wasm_path: wasmPath,
  wasm_size: wasmBytes.length,
  cycles: cyclesRun,
  run_ms: runMs,
  init_ms: initMs,
  load_ms: loadMs,
  cycles_per_sec: cyclesRun / (runMs / 1000),
  final_pc: pc,
  signal_count: signalCount,
  runner_kind: kind,
  speaker_toggles: speakerToggles
};

process.stdout.write(JSON.stringify(result) + '\n');
