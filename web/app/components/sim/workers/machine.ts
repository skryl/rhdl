import { initializeTraceCapture } from '../services/trace_control';
import { resetBoard } from '../services/reset_sequence';
import { initializeApple2Mode } from '../services/initializer_runtime_service';
import { resolveRunnerIoConfig } from '../../runner/lib/io_config';
import type { WasmIrSimulator } from '../runtime/wasm_ir_simulator';
import type {
  Advance, Execution, MachineCommand, MachineInit, MachineMetadata, MachineResult, Snapshot
} from '../runtime/machine_protocol';

export function createMachine(sim: WasmIrSimulator, init: MachineInit) {
  const io = {
    enabled: false,
    ioConfig: resolveRunnerIoConfig(init.preset),
    baseRomBytes: null
  };
  const inputs: string[] = sim.input_names();
  const outputs: string[] = sim.output_names();
  // UI indices are stable slots in the snapshot, independent of the
  // particular backend's internal signal numbering and aliases.
  const names: string[] = [];
  const indices: number[] = [];
  for (const name of new Set([...init.names, ...inputs, ...outputs, ...init.clocks])) {
    const index = sim.get_signal_idx(name);
    if (index < 0 && !sim.has_signal(name)) continue;
    names.push(name);
    indices.push(index);
  }

  async function boot(): Promise<MachineMetadata> {
    const log: string[] = [];
    const watches: string[] = [];
    // The source map contains lookup functions used only by the inspector.
    // It is loaded separately in the page. All guest assets stay here.
    await initializeApple2Mode({
      runtime: { sim },
      state: { apple2: io, backend: sim.backend.id },
      preset: { ...init.preset, defaultSrcmap: null },
      transferChunkBytes: init.transferChunkBytes,
      addWatchSignal: (name: string) => watches.push(name),
      fetchImpl: (path: string, options?: RequestInit) => fetch(new URL(path, init.baseURL), options),
      log: (message: string) => log.push(message)
    });
    initializeTraceCapture(sim, !!init.traceEnabled);
    return {
      backend: sim.backend.id, features: sim.features, runner: sim.runner_kind(),
      runnerMode: sim.runner_mode(), memoryMode: sim.memory_mode(),
      inputNames: inputs, outputNames: outputs, names,
      registers: sim.reg_count(), signalCount: sim.signal_count(),
      clocks: init.clocks.map(name => [name, sim.clock_mode(name)]),
      io, watches, log
    };
  }

  function snapshot(): Snapshot {
    const enabled = sim.trace_enabled();
    const signals = new Uint32Array(indices.length);
    for (let i = 0; i < signals.length; i++) {
      signals[i] = indices[i] < 0 ? sim.peek(names[i]) : sim.peek_by_idx(indices[i]);
    }
    return {
      signals,
      trace: {
        enabled, changes: sim.trace_change_count(),
        vcd: enabled ? sim.trace_take_live_vcd() : ''
      }
    };
  }

  function advance({ count, clock, key, breakpoints = [] }: Advance): Execution {
    const out: Execution = { cycles_run: 0, key_cleared: false, speaker_toggles: 0, text_dirty: false };
    const stops = breakpoints.map(bp => ({ ...bp, index: sim.get_signal_idx(bp.name) }));
    while (out.cycles_run < count) {
      const ticks = stops.length ? 1 : count - out.cycles_run;
      const runner = io.enabled && sim.runner_run_cycles(ticks, key ?? 0, key != null && !out.key_cleared);
      if (runner && runner.cycles_run) {
        out.cycles_run += runner.cycles_run;
        out.speaker_toggles += runner.speaker_toggles;
        out.key_cleared ||= !!runner.key_cleared;
        out.text_dirty ||= !!runner.text_dirty;
        sim.captureTraceIfEnabled();
      } else {
        if (clock) sim.run_clock_ticks(clock, ticks);
        else sim.run_ticks(ticks);
        out.cycles_run += ticks;
      }
      for (const { name, index, value } of stops) {
        const current = index < 0 ? sim.peek(name) : sim.peek_by_idx(index);
        if (BigInt(current) === value) {
          out.hit = { signal: name, value };
          return out;
        }
      }
    }
    return out;
  }

  return async (command: MachineCommand): Promise<MachineResult> => {
    switch (command.type) {
      case 'boot': return { metadata: await boot(), snapshot: snapshot() };
      case 'vcd': return { vcd: sim.trace_to_vcd() };
      case 'trace':
        if (command.action === 'start') {
          sim.trace_start();
          sim.trace_capture();
        } else if (command.action === 'stop') sim.trace_stop();
        else sim.trace_clear();
        return { snapshot: snapshot() };
      case 'reset': {
        const enabled = sim.trace_enabled();
        if (command.releaseCycles == null) sim.reset();
        else resetBoard(sim, command.releaseCycles);
        initializeTraceCapture(sim, enabled);
        return { snapshot: snapshot() };
      }
      case 'advance': return { execution: advance(command), snapshot: snapshot() };
    }
  };
}
