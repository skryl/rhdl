// Run with "bundle exec rake web:verify". Exercise the same ABI and metadata
// reader as the browser, using the exact binaries served by the web bundle.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { createWasmImportObject } from '../app/components/sim/controllers/runtime_controller';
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

function trace(path: string, json: string, backend: 'compiler' | 'interpreter') {
  const meta = parseIrMeta(json);
  const instance = new WebAssembly.Instance(loadSimulator(path));
  const sim = new WasmIrSimulator(instance, json, backend);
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

const examples = join(import.meta.dir, '..', '..', 'examples');

function exerciseRunner(json: string, path: string, backend: string, runner: string) {
  const instance = new WebAssembly.Instance(loadSimulator(path), createWasmImportObject());
  const sim = new WasmIrSimulator(instance, json, backend);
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
assert(args.length > 0 && args.length % 2 === 0, 'Expected pairs of runtime JSON and AOT WASM files');
for (let i = 0; i < args.length; i += 2) {
  const [input, compiler] = args.slice(i, i + 2);
  const json = readFileSync(input, 'utf8');
  const reference = trace(interpreter, json, 'interpreter');
  assert.deepEqual(trace(compiler, json, 'compiler'), reference, basename(compiler));
  const runner = basename(input, '.json').replace(/^cpu_lib_hdl$/, 'cpu8bit');
  const backends = { interpreter, compiler } as Record<string, string>;
  if (runner === 'apple2' || runner === 'riscv') {
    for (const backend of ['arcilator', 'verilator']) {
      backends[backend] = join(dirname(compiler), runner + '_' + backend + '.wasm');
    }
  }
  for (const [backend, binary] of Object.entries(backends)) {
    exerciseRunner(json, binary, backend, runner);
  }
  console.log('Verified', basename(input), 'with', Object.values(backends).map(p => basename(p)).join(', '));
}
