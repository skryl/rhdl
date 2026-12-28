import { workspaceRoot } from './paths';
import { validatePlan } from '../app/components/sim/runtime/execution_plan';
// Run with "bundle exec rake web:verify". Exercise the same ABI and metadata
// reader as the browser, using the exact binaries served by the web bundle.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import {
  initializeGameBoy, readGameBoyFrame, restoreGameBoyCheckpoint, setGameBoyButtons
} from '../app/components/gameboy/lib/board';
import { captureState, restoreState, scenes } from '../app/components/gameboy/lib/checkpoints';
import { createWasmImportObject } from '../app/components/sim/controllers/runtime_controller';
import { LiveVcdParser } from '../app/components/sim/runtime/live_vcd_parser';
import { parseIrMeta } from '../app/core/lib/ir_meta_utils';
import { WasmIrSimulator } from '../app/components/sim/runtime/wasm_ir_simulator';

const interpreter = join(import.meta.dir, '..', 'assets', 'pkg', 'ir_interpreter.wasm');

function loadSimulator(path: string) {
  const bytes = readFileSync(path);
  // Source locations in Rust panics and HDL assertions are visible in the
  // distributed binaries, even in release builds. Require remapped paths.
  const localSource = /\/(?:home|Users|workspace|tmp|private\/var\/folders)\/[^\0\r\n]{1,384}\.(?:rs|cpp|h|v)\b/;
  assert(!localSource.test(bytes.toString('latin1')), basename(path) + ' contains a local source path');
  return new WebAssembly.Module(bytes);
}

function trace(path: string, json: string, backend: 'compiler' | 'interpreter', plan: Uint8Array) {
  const meta = parseIrMeta(json);
  const instance = new WebAssembly.Instance(loadSimulator(path));
  const sim = new WasmIrSimulator(instance, json, backend, 14, plan);
  try {
    const inputs = sim.input_names() as string[];
    const outputs = sim.output_names() as string[];
    assert(inputs.length > 0 && outputs.length > 0 && sim.reg_count() > 0);
    for (const name of [...inputs, ...outputs]) {
      assert.equal(sim.signal_width(name), meta.widths.get(name), basename(path) + ' ' + name);
    }
    const clock = inputs.find(name => /^clk($|_)/.test(name));
    const reset = inputs.find(name => /^(reset|rst)$/.test(name));
    assert(clock && reset && meta.clockCandidates.includes(clock), 'Missing clock or reset');
    const cycles = [];
    for (let i = 0; i < 5; ++i) {
      assert(sim.poke(reset, i === 0 ? 1 : 0));
      assert(sim.poke(clock, 0));
      sim.evaluate();
      assert(sim.poke(clock, 1));
      sim.tick();
      assert.equal(sim.peek(clock), 1);
      cycles.push(Object.fromEntries(outputs.map(name => [name, sim.peek(name)])));
    }
    return cycles;
  } finally {
    sim.destroy();
  }
}

const examples = join(workspaceRoot, 'examples');

// A tap lasts exactly one simulated frame. Prince of Persia stores FF00's two
// groups in FF8B with directions in the high nibble. On release, wait for the
// game's normal animation and compare the full LCD with the Verilator replay.
// Compare Verilator's complete field stream, all four RAMs, pins, LCD,
// cartridge mapper and clock phase across two schedules of the same model.
function compareVerilatorClocks(sim: WasmIrSimulator, exercise: () => Uint8Array[]) {
  const initial = captureState(sim);
  assert(sim.runner_set_gameboy_schedule(false), 'Plain Verilator unavailable');
  const reference = exercise();
  restoreState(sim, initial);
  assert(sim.runner_set_gameboy_schedule(true), 'Scheduled Verilator unavailable');
  const actual = exercise();
  assert.equal(actual.length, reference.length);
  for (const [i, bytes] of reference.entries()) {
    assert.equal(actual[i].length, bytes.length);
    const offset = bytes.findIndex((value, pos) => value !== actual[i][pos]);
    assert.equal(offset, -1, 'Verilator state differs at sample ' + i + ', byte ' + offset);
  }
}

function verifyVerilatorBus(sim: WasmIrSimulator) {
  const cartridge = new Uint8Array(0x10000);
  cartridge[0x147] = 1;
  cartridge[0x148] = 1;
  cartridge[0x8000] = 0x42;
  const boot = new Uint8Array(256);
  boot.set([
    0x3e, 0x02, 0xea, 0x00, 0x20, // map MBC1 bank 2
    0xfa, 0x00, 0x40,             // A = first byte of bank 2
    0xe0, 0x80, 0xea, 0x00, 0xc0, // save in HRAM and WRAM
    0xea, 0x00, 0x80,             // save in VRAM with LCD off
    0x18, 0xfe
  ]);
  initializeGameBoy(sim, boot, cartridge);
  compareVerilatorClocks(sim, () => {
    const snapshots = [];
    for (const n of [2, 7, 1, 13, 33, 8, 95]) {
      assert.equal(sim.runner_run_cycles(n)?.cycles_run, n);
      snapshots.push(captureState(sim));
    }
    assert.equal(sim.runner_read_zpram(0), 0x42);
    assert.equal(sim.runner_read_wram(0), 0x42);
    assert.equal(sim.runner_read_vram(0), 0x42);
    sim.runner_write_wram(7, 0x87);
    sim.runner_write_vram(11, 0x53);
    sim.runner_write_zpram(13, 0x45);
    for (const pin of ['is_sgb', 'is_gbc', 'reset']) {
      for (const level of [1, 0]) {
        sim.poke(pin, level);
        assert.equal(sim.runner_run_cycles(23)?.cycles_run, 23);
        snapshots.push(captureState(sim));
      }
    }
    return snapshots;
  });

  // Enable audio and the LCD so the scheduled clocks can handle the
  // extended decoder and both the read and write edges of RLC (HL).
  boot.fill(0);
  boot.set([
    0x3e, 0x80, 0xe0, 0x26, // NR52
    0x3e, 0x91, 0xe0, 0x40, // LCDC
    0x21, 0x00, 0xc0,       // HL = C000
    0x36, 0x81, 0xcb, 0x06, // (HL) = 81, RLC (HL)
    0x7e, 0xe0, 0x87,       // A = (HL), FF87 = A
    0xcb, 0x37,             // SWAP A
    0xea, 0x01, 0xc0,       // C001 = A
    0x18, 0xfe
  ]);
  initializeGameBoy(sim, boot, cartridge);
  compareVerilatorClocks(sim, () => {
    const states = [];
    for (const n of [11, 43, 7, 2, 3, 9, 13, 31, 53, 113]) {
      assert.equal(sim.runner_run_cycles(n)?.cycles_run, n);
      states.push(captureState(sim));
    }
    assert.equal(sim.runner_read_wram(0), 0x03);
    assert.equal(sim.runner_read_wram(1), 0x30);
    assert.equal(sim.runner_read_zpram(7), 0x03);
    return states;
  });

  // Exercise all 256 CB opcodes, including the (HL) forms, and a store
  // in every address page. The last store proves the whole program ran.
  boot.fill(0);
  boot.set([
    0xf3, 0x3e, 0x80, 0xe0, 0x26, // DI, enable sound
    0x3e, 0x91, 0xe0, 0x40,       // enable LCD
    0xc3, 0x00, 0x02               // JP $0200
  ]);
  cartridge.fill(0);
  let pc = 0x200;
  for (let op = 0; op < 256; op++) {
    const code = [
      0x01, op, op ^ 0xaa, 0x11, op ^ 0x55, op, // BC, DE
      0x21, op, 0xc0, 0x36, op ^ 0xa5,          // HL, (HL)
      0x3e, op, 0xc6, 0x61, 0xcb, op,           // ADD, CB
      0xea, 0x80, op                            // store A
    ];
    cartridge.set(code, pc);
    pc += code.length;
  }
  cartridge.set([0x3e, 0xa5, 0xea, 0xe0, 0xdf, 0x18, 0xfe], pc);
  initializeGameBoy(sim, boot, cartridge);
  compareVerilatorClocks(sim, () => {
    const states = [];
    for (let i = 0; i < 96; i++) {
      const n = 257 + ((i * 79) & 511);
      assert.equal(sim.runner_run_cycles(n)?.cycles_run, n);
      states.push(captureState(sim));
    }
    assert.equal(sim.runner_read_wram(0x1fe0), 0xa5);
    assert(sim.peek('debug_pc') >= pc + 5 && sim.peek('debug_pc') <= pc + 7);
    return states;
  });
}

function exerciseGameBoyCheckpoints(
  sim: WasmIrSimulator, backend: string, json: string, boot: Uint8Array, cartridge: Uint8Array
) {
  const file = backend === 'compiler' ? 'pop.checkpoints' : `pop.${backend}.checkpoints`;
  const bundle = readFileSync(join(import.meta.dir, '..', 'assets/fixtures/gameboy/roms', file));
  const taps = [
    ['title', 0x80, 0x08, 2, '23236359e79a1622a96bf445e6dfee299b7fc8556b242a59700e3bba28ef0678'],
    ['menu', 0x01, 0x10, 7, 'c9e0d07ae80310a16e4c6274b0d04d4a4d4e4a4b7546e7098b82055a466f1893'],
    ['level1', 0x08, 0x80, 6, 'e4ddf0d1e3ff92176ab081339fefa749d2dcc1bc3be3db401c52d6d18f7ca3a6']
  ] as const;
  for (const [name, button, pressed, frames, lcd] of taps) {
    const dots = restoreGameBoyCheckpoint(sim, boot, cartridge, json, bundle, name === 'menu' ? undefined : name);
    assert.equal(dots, scenes[name].dots);
    const frame = 456 * 154;
    if (name === 'level1' && (backend === 'verilator' || backend === 'arcilator')) {
      // The live clock stops at the first VBlank even if a requested batch
      // spans multiple frames. Exact steps never acquire this limit.
      const resumed = captureState(sim);
      const first = sim.runner_run_cycles(frame * 2, 0, false, true);
      assert(first && first.cycles_run > 0 && first.cycles_run <= frame, backend + ' missed VBlank');
      assert.equal(first.frames_completed, 1);
      const second = sim.runner_run_cycles(frame * 2, 0, false, true);
      assert.equal(second?.cycles_run, frame);
      assert.equal(second?.frames_completed, 1);
      const atVBlank = captureState(sim);
      restoreState(sim, resumed);
      assert.equal(sim.runner_run_cycles(first.cycles_run + frame)?.cycles_run, first.cycles_run + frame);
      assert.deepEqual(captureState(sim), atVBlank, backend + ' LCD boundary changed board state');
      restoreState(sim, resumed);
    }
    if (backend === 'verilator' && name === 'level1') {
      const resumed = captureState(sim);
      compareVerilatorClocks(sim, () => {
        const samples = [];
        for (const mask of [1, 0, 8, 0x90]) {
          setGameBoyButtons(sim, mask);
          for (const n of [1, 7, 3999, 12001, 54731]) {
            assert.equal(sim.runner_run_cycles(n)?.cycles_run, n);
            samples.push(captureState(sim));
          }
        }
        return samples;
      });
      restoreState(sim, resumed);
    }
    setGameBoyButtons(sim, button);
    assert.equal(sim.runner_run_cycles(frame)?.cycles_run, frame);
    assert.equal(sim.runner_read_zpram(0x0b), pressed, name + ' FF8B');
    setGameBoyButtons(sim, 0);
    assert.equal(sim.peek('joystick'), 0xff);
    const remaining = frame * (frames - 1);
    assert.equal(sim.runner_run_cycles(remaining)?.cycles_run, remaining);
    assert.equal(createHash('sha256').update(readGameBoyFrame(sim)).digest('hex'), lcd, name + ' after tap');
  }
}

function exerciseGameBoy(sim: WasmIrSimulator, backend: string, json: string) {
  const roms = join(examples, 'gameboy/software/roms');
  const boot = readFileSync(join(roms, 'dmg_boot.bin'));
  const cartridge = readFileSync(join(roms, 'pop.gb'));
  initializeGameBoy(sim, boot, cartridge);
  assert.equal(sim.peek('speedup'), 1);
  assert.equal(sim.peek('joystick'), 0xff);
  assert.equal(sim.runner_frame_count(), 0);
  assert.deepEqual(sim.runner_read_memory(0x100, 16), new Uint8Array(cartridge.subarray(0x100, 0x110)));
  assert.equal(sim.runner_read_memory(0x4000, 1)[0], cartridge[0x4000]);
  assert.equal(sim.runner_run_cycles(1000)?.cycles_run, 1000);
  assert.equal(sim.peek('debug_pc'), 0x000b);
  assert.equal(sim.peek('debug_sp'), 0xfffe);
  assert(readGameBoyFrame(sim).every(shade => shade === 0));

  // The real boot takes millions of dots to show its first nonblank pixels.
  // This short guest reads both P1 groups and draws a striped tile instead.
  const diagnostic = new Uint8Array(256);
  diagnostic.set([
    0x3e, 0x20, 0xe0, 0x00, 0xf0, 0x00, 0xe0, 0x80, // FF80 = directions
    0x3e, 0x10, 0xe0, 0x00, 0xf0, 0x00, 0xe0, 0x81, // FF81 = buttons
    0x21, 0x00, 0x80, 0x06, 0x10, 0x3e, 0x55,       // HL = tile 0, B = 16, A = $55
    0x22, 0x05, 0x20, 0xfc,                         // fill both bitplanes
    0x3e, 0xe6, 0xe0, 0x47, 0x3e, 0x91, 0xe0, 0x40, // palette and LCD enable
    0x18, 0xfe                                      // wait
  ]);
  initializeGameBoy(sim, diagnostic, cartridge);
  setGameBoyButtons(sim, 0x91); // Right, A and Start
  assert.equal(sim.runner_run_cycles(1024)?.cycles_run, 1024);
  assert.equal(sim.runner_read_zpram(0), 0xee);
  assert.equal(sim.runner_read_zpram(1), 0xd6);
  const pixels = readGameBoyFrame(sim);
  const scratch = new Uint8Array(pixels.length).fill(0xff);
  assert(readGameBoyFrame(sim, scratch) === scratch, backend + ' allocated an extra LCD buffer');
  assert.deepEqual(scratch, pixels);
  assert.deepEqual(readGameBoyFrame(sim, scratch.subarray(1)), pixels, 'Resize short LCD buffers');
  assert(pixels.slice(0, 160).every((shade, x) => shade === 2 + (x & 1)), 'Game Boy LCD row');
  setGameBoyButtons(sim, 0);
  assert.equal(sim.peek('joystick'), 0xff);

  // Resume mid-frame. Check every pin and memory byte against continuous
  // execution after crossing the next scanline.
  const before = captureState(sim);
  assert.equal(sim.runner_run_cycles(512)?.cycles_run, 512);
  const continued = captureState(sim);
  initializeGameBoy(sim, diagnostic, cartridge);
  restoreState(sim, before);
  assert.equal(sim.runner_run_cycles(512)?.cycles_run, 512);
  const buffer = before.slice();
  assert(captureState(sim, buffer) === buffer, backend + ' allocated an extra worker state buffer');
  assert.deepEqual(buffer, continued);
  // Reject bad magic, LCD coordinates, bank, reset width or pixel shades
  // before mutating the board. The first pin follows the 20-byte header.
  const pinByte = backend === 'compiler' || backend === 'interpreter' ? 20 : 23;
  for (const [offset, value] of [[0, 0], [4, 160], [8, 32], [pinByte, 0x80], [before.length - 1, 4]]) {
    const invalid = before.slice();
    invalid[offset] = value;
    assert.throws(() => restoreState(sim, invalid), /checkpoint/);
  }
  assert.throws(() => restoreState(sim, before.slice(1)), /checkpoint/);
  assert.deepEqual(captureState(sim), continued, 'Failed restore must leave the running board untouched');
  if (backend !== 'interpreter') {
    exerciseGameBoyCheckpoints(sim, backend, json, boot, cartridge);
    if (backend === 'verilator') verifyVerilatorBus(sim);
  }

  // A smaller cartridge cannot inherit stale banks, memory or LCD data.
  initializeGameBoy(sim, diagnostic, new Uint8Array(0x4000));
  assert.equal(sim.runner_read_memory(0x4000, 1)[0], 0xff);
  assert.equal(sim.runner_read_zpram(0), 0);
  assert.equal(sim.runner_read_vram(0), 0);
  assert(readGameBoyFrame(sim).every(shade => shade === 0));
}

function verifyPinTrace(sim: WasmIrSimulator, json: string, path: string) {
  assert.equal(sim.trace_enabled(), false, basename(path));
  sim.trace_all_signals();
  assert(sim.trace_start(), basename(path) + ' cannot start tracing');
  sim.trace_capture();
  sim.trace_stop();
  const parser = new LiveVcdParser();
  const vcd = sim.trace_take_live_vcd();
  assert.ok(vcd, basename(path) + ' produced an empty VCD');
  assert.equal(vcd, sim.trace_to_vcd());
  parser.ingest(vcd);
  const pins = new Set<string>([...sim.input_names(), ...sim.output_names()]);
  const { widths } = parseIrMeta(json);
  assert.ok(pins.size > 0);
  assert.equal(parser.signalIds.size, pins.size);
  for (const name of pins) {
    const label = basename(path) + ' ' + name;
    assert.equal(parser.signalWidths.get(name), widths.get(name), label);
    assert.equal(parser.value(name), sim.peek(name) >>> 0, label);
  }
}

function verifySignalSnapshot(sim: WasmIrSimulator, json: string, path: string) {
  // Compare the worker's slot order with independent name-based reads.
  // HDL engines may expose only board pins, while Rust also has internal nets.
  const available = new Set<string>([...parseIrMeta(json).names, ...sim.input_names(), ...sim.output_names()]);
  const names = Array.from(available).filter(name => sim.has_signal(name));
  assert.ok(names.length > 0, basename(path) + ' has no readable signals');
  const values = sim.peekSignals(names, names.map(name => sim.get_signal_idx(name)));
  for (const [slot, name] of names.entries()) {
    assert.equal(values[slot], sim.peek(name) >>> 0, basename(path) + ' snapshot of ' + name);
  }
}

function exerciseRunner(json: string, path: string, backend: string, runner: string, plan: Uint8Array) {
  const instance = new WebAssembly.Instance(loadSimulator(path), createWasmImportObject());
  const sim = new WasmIrSimulator(instance, json, backend, 14, plan);
  try {
    assert.equal(sim.runner_kind(), runner, basename(path));
    if (runner === 'cpu8bit') {
      const program = readFileSync(join(examples, '8bit/software/bin/conway_glider_80x24.bin'));
      assert(sim.runner_load_memory(program, 0));
      assert(sim.runner_set_reset_vector(0x20));
      sim.reset();
      assert.equal(sim.peek('pc_out'), 0x20);
      assert.equal(sim.runner_run_cycles(12000)?.cycles_run, 12000);
      assert(sim.runner_read_memory(0x800, 80 * 24).includes(35), 'Expected a live glider cell');
    } else if (runner === 'gameboy') {
      exerciseGameBoy(sim, backend, json);
    } else if (runner === 'riscv') {
      const kernel = readFileSync(join(examples, 'riscv/software/bin/xv6_kernel.bin'));
      assert(sim.runner_load_memory(kernel, 0x80000000));
      assert(sim.runner_set_reset_vector(0x80000000));
      sim.reset();
      assert.equal(sim.peek('debug_pc') >>> 0, 0x80000000, basename(path));
      // The first JAL stores the return address before changing the PC.
      assert.equal(sim.runner_run_cycles(9)?.cycles_run, 9);
      assert.equal(sim.peek('debug_pc') >>> 0, 0x800000c4);
      assert.equal(sim.peek('data_wdata') >>> 0, 0x80000020);
    } else if (runner === 'apple2') {
      assert(sim.runner_load_rom(readFileSync(join(examples, 'apple2/software/roms/appleiigo.rom'))));
      const bytes = new Uint8Array([0x51, 0x72]);
      assert(sim.runner_load_memory(bytes, 0x400));
      sim.reset();
      assert.deepEqual(Array.from(sim.runner_read_memory(0x400, 2)), Array.from(bytes));
      assert.equal(sim.runner_run_cycles(16)?.cycles_run, 16);
    }
    verifySignalSnapshot(sim, json, path);
    if (backend === 'arcilator' || backend === 'verilator') verifyPinTrace(sim, json, path);
  } finally {
    sim.destroy();
  }
}

// Probe both ends of a 257-bit ROM word through narrow output ports.
// The stored decimal text must survive the JS and Rust JSON readers intact.
function verifyWideMemory() {
  const addr = { kind: 'signal', name: 'addr', width: 1 };
  const word = { kind: 'memory_read', memory: 'mem', addr, width: 257 };
  const slice = (start: number, width: number) => ({
    kind: 'slice', base: word, range_begin: start, range_end: start + width - 1, width
  });
  const json = JSON.stringify({
    circt_json_version: 1,
    dialects: ['hw', 'comb', 'seq'],
    modules: [{
      name: 'web_memory',
      ports: [
        { name: 'addr', direction: 'in', width: 1 },
        { name: 'lo', direction: 'out', width: 8 },
        { name: 'hi', direction: 'out', width: 1 }
      ],
      memories: [{ name: 'mem', depth: 2, width: 257, initial_data: [((1n << 256n) | 29n).toString(), 243] }],
      assigns: [{ target: 'lo', expr: slice(0, 8) }, { target: 'hi', expr: slice(256, 1) }],
      nets: [], regs: [], processes: [], instances: [], write_ports: [], sync_read_ports: [], parameters: {}
    }]
  });

  const sim = new WasmIrSimulator(new WebAssembly.Instance(loadSimulator(interpreter)), json);
  try {
    for (const address of [0, 1, 0]) {
      assert(sim.poke('addr', address));
      sim.evaluate();
      assert.deepEqual([sim.peek('hi'), sim.peek('lo')], address ? [0, 243] : [1, 29]);
      sim.reset();
    }
  } finally {
    sim.destroy();
  }
}

// Earlier binaries sampled reset only at a clock edge. Exercise a pulse
// that ends before the next edge and distinguish it from power-on state.
function verifyAsyncReset() {
  const json = JSON.stringify({
    circt_json_version: 1,
    dialects: ['hw', 'comb', 'seq'],
    modules: [{
      name: 'web_reset',
      ports: [
        { name: 'clk', direction: 'in', width: 1 },
        { name: 'rst', direction: 'in', width: 1 },
        { name: 'q', direction: 'out', width: 8 }
      ],
      regs: [{ name: 'state', width: 8, reset_value: 165 }],
      assigns: [{ target: 'q', expr: { kind: 'signal', name: 'state', width: 8 } }],
      processes: [{
        name: 'capture', clocked: true, clock: 'clk',
        async_reset: { signal: 'rst', values: { state: 3 } },
        statements: [{
          kind: 'seq_assign', target: 'state',
          expr: {
            kind: 'mux', width: 8, condition: { kind: 'signal', name: 'rst', width: 1 },
            when_true: { kind: 'literal', value: 3, width: 8 },
            when_false: { kind: 'literal', value: 17, width: 8 }
          }
        }]
      }],
      nets: [], memories: [], instances: [], write_ports: [], sync_read_ports: [], parameters: {}
    }]
  });
  const sim = new WasmIrSimulator(new WebAssembly.Instance(loadSimulator(interpreter)), json);
  try {
    for (const [reset, expected] of [[0, 165], [1, 3], [0, 3]]) {
      assert(sim.poke('rst', reset));
      sim.evaluate();
      assert.equal(sim.peek('q'), expected, 'Asynchronous reset between rising edges');
    }
    assert(sim.poke('clk', 1));
    sim.tick();
    assert.equal(sim.peek('q'), 17);
  } finally {
    sim.destroy();
  }
}

verifyAsyncReset();
verifyWideMemory();

const args = process.argv.slice(2);
assert(args.length > 0 && args.length % 2 === 0, 'Expected pairs of RHDP and AOT WASM files');
for (let i = 0; i < args.length; i += 2) {
  const [input, compiler] = args.slice(i, i + 2);
  assert(input.endsWith('.rhdp'), 'Expected a host-built plan');
  const plan = readFileSync(input);
  const json = readFileSync(input.slice(0, -5) + '.json', 'utf8');
  const descriptor = JSON.parse(json).rhdl_model;
  assert(descriptor, 'Missing model metadata');
  validatePlan(plan, descriptor);
  const reference = trace(interpreter, json, 'interpreter', plan);
  assert.deepEqual(trace(compiler, json, 'compiler', plan), reference, basename(compiler));
  const runner = basename(input, '.rhdp').replace(/^cpu_lib_hdl$/, 'cpu8bit');
  const backends = { interpreter, compiler } as Record<string, string>;
  if (runner === 'apple2' || runner === 'riscv' || runner === 'gameboy') {
    for (const backend of ['arcilator', 'verilator']) {
      backends[backend] = join(dirname(compiler), runner + '_' + backend + '.wasm');
    }
  }
  for (const [backend, binary] of Object.entries(backends)) {
    exerciseRunner(json, binary, backend, runner, plan);
  }
  console.log('Verified', basename(input), 'with', Object.values(backends).map(p => basename(p)).join(', '));
}
