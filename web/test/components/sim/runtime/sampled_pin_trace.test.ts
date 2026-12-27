import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createWasmImportObject } from '../../../../app/components/sim/controllers/runtime_controller';
import { LiveVcdParser } from '../../../../app/components/sim/runtime/live_vcd_parser';
import { WasmIrSimulator } from '../../../../app/components/sim/runtime/wasm_ir_simulator';

for (const backend of ['verilator', 'arcilator']) {
  test(backend + ' Game Boy streams exposed pins only on request, preserves them on stop and clears them', () => {
    // These models contain their own pin table. No generated IR or ROM needed.
    const bytes = readFileSync(new URL('../../../../assets/pkg/gameboy_' + backend + '.wasm', import.meta.url));
    const wasm = new WebAssembly.Instance(new WebAssembly.Module(bytes), createWasmImportObject());
    const sim = new WasmIrSimulator(wasm, '{}', backend);
    try {
      const read = sim.peek_by_idx.bind(sim);
      let reads = 0;
      sim.peek_by_idx = (index: number) => { reads++; return read(index); };
      sim.trace_clear_signals();
      sim.trace_all_signals();
      sim.trace_set_timescale('1ns');
      sim.trace_set_module_name('rhdl_top');
      sim.trace_capture();
      assert.equal(sim.trace_enabled(), false);
      assert.equal(reads, 0);
      assert.equal(sim.trace_take_live_vcd(), '');
      assert.equal(sim.trace_to_vcd(), '');
      assert.equal(sim.trace_start(), true);
      assert.equal(sim.trace_enabled(), true);
      assert.equal(sim.trace_signal_count(), new Set([...sim.input_names(), ...sim.output_names()]).size);
      sim.poke('joystick', 255);
      sim.trace_capture();
      const initial = sim.trace_take_live_vcd();
      assert.match(initial, /\$scope module rhdl_top \$end/);
      assert.match(initial, /\$timescale 1ns \$end/);
      assert.match(initial, /\$comment .*sample.*batch/i);
      assert.match(initial, /\$var wire 8 \S+ joystick \$end/);
      assert.ok(reads > 0);
      const parser = new LiveVcdParser();
      parser.ingest(initial);
      assert.equal(parser.value('joystick'), 255);
      const firstCount = sim.trace_change_count();
      sim.trace_capture();
      assert.equal(sim.trace_change_count(), firstCount);
      sim.poke('joystick', 0x7e);
      sim.trace_capture();
      assert.equal(sim.trace_change_count(), firstCount + 1);
      const delta = sim.trace_take_live_vcd();
      assert.doesNotMatch(delta, /\$var/);
      assert.equal(sim.trace_take_live_vcd(), '');
      parser.ingest(delta);
      assert.equal(parser.latestTime(), 2);
      assert.equal(parser.value('joystick'), 0x7e);
      sim.trace_stop();
      const afterStop = reads;
      sim.poke('joystick', 0xff);
      sim.trace_capture();
      assert.equal(reads, afterStop);
      assert.equal(sim.trace_take_live_vcd(), '');
      assert.equal(sim.trace_to_vcd(), initial + delta);
      sim.trace_start();
      sim.trace_capture();
      parser.ingest(sim.trace_take_live_vcd());
      assert.equal(parser.value('joystick'), 255);
      sim.trace_clear();
      assert.equal(sim.trace_enabled(), true);
      assert.equal(sim.trace_change_count(), 0);
      assert.equal(sim.trace_to_vcd(), '');
      sim.trace_capture();
      assert.match(sim.trace_take_live_vcd(), /\$enddefinitions \$end\n#0\n/);
    } finally {
      sim.destroy();
    }
  });
}
