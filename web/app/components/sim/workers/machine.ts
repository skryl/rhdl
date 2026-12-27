import { readMemoryWindow, screenLayout, writeMappedKey } from '../services/machine_io';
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

  let uartLength = -1;

  function captureIo(frame: Snapshot) {
    if (!io.enabled) return;
    const { display, sound } = io.ioConfig;
    if (sound.enabled && sound.mode === 'memory_mapped' && sound.addr != null) {
      frame.sound = sim.memory_read_byte(sound.addr, { mapped: true });
    }
    if (sim.runner_kind() === 'riscv') {
      const length = sim.runner_riscv_uart_tx_len();
      if (length !== uartLength) {
        uartLength = length;
        const count = Math.min(length, 65536);
        const bytes = count ? sim.runner_riscv_uart_tx_bytes(length - count, count) : new Uint8Array();
        frame.uart = { length, bytes };
      }
    }
    if (!display.enabled || display.mode === 'uart') return;
    const { dumpStart, dumpLength } = screenLayout(display.text, display.mode);
    const region = (start: number, length: number, mapped: boolean) => ({
      start, mapped, bytes: sim.memory_read(start, length, { mapped })
    });
    frame.screens = [region(dumpStart, dumpLength, true)];
    if (display.mode === 'apple2') frame.screens.push(region(0x2000, 0x2000, false));
  }

  function snapshot(): Snapshot {
    const enabled = sim.trace_enabled();
    const signals = new Uint32Array(indices.length);
    for (let i = 0; i < signals.length; i++) {
      signals[i] = indices[i] < 0 ? sim.peek(names[i]) : sim.peek_by_idx(indices[i]);
    }
    const frame: Snapshot = {
      signals,
      trace: {
        enabled, changes: sim.trace_change_count(),
        vcd: enabled ? sim.trace_take_live_vcd() : ''
      }
    };
    captureIo(frame);
    return frame;
  }

  // Adjust the next run quantum to keep Pause and input responsive. A
  // single-step command always executes the full requested fragment.
  let runLimit = 4096;
  let debugLimit = 64;
  function advance({ count, clock, key, breakpoints = [], interactive }: Advance): Execution {
    const limit = breakpoints.length ? debugLimit : runLimit;
    const started = performance.now();
    if (interactive) count = Math.min(count, limit);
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
    if (interactive) {
      const elapsed = Math.max(0.01, performance.now() - started);
      if (count === limit || elapsed > 12) {
        const next = Math.max(1, Math.min(65536, limit * 2, Math.floor(12 * out.cycles_run / elapsed)));
        if (stops.length) debugLimit = next;
        else runLimit = next;
      }
    }
    return out;
  }

  return async (command: MachineCommand): Promise<MachineResult> => {
    switch (command.type) {
      case 'boot': return { metadata: await boot(), snapshot: snapshot() };
      case 'input': {
        const keyboard = io.ioConfig.keyboard;
        if (keyboard.mode === 'uart') {
          sim.runner_riscv_uart_receive_bytes(command.bytes);
          return {};
        }
        for (const key of command.bytes) {
          writeMappedKey((addr, value) => sim.memory_write_byte(addr, value, { mapped: true }), keyboard, key);
        }
        return { snapshot: snapshot() };
      }
      case 'read': {
        const { offset, length, mapped, addressSpace } = command;
        const read = (start: number, count: number) => sim.memory_read(start, count, { mapped });
        return { bytes: addressSpace
          ? readMemoryWindow(read, offset, length, addressSpace) : read(offset, length) };
      }
      case 'write':
        return {
          ok: sim.memory_write_byte(command.address, command.value, { mapped: command.mapped }),
          snapshot: snapshot()
        };
      case 'load': {
        const ok = command.rom ? sim.runner_load_rom(command.bytes, command.offset)
          : sim.memory_load(command.bytes, command.offset, { isRom: false });
        return { ok, snapshot: snapshot() };
      }
      case 'resetVector':
        return { ok: sim.runner_set_reset_vector(command.address) };
      case 'vcd': return { vcd: sim.trace_to_vcd() };
      case 'trace':
        if (command.action === 'start') {
          sim.trace_start();
          sim.trace_capture();
        } else if (command.action === 'stop') sim.trace_stop();
        else sim.trace_clear();
        return { snapshot: snapshot() };
      case 'reset': {
        uartLength = -1;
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
