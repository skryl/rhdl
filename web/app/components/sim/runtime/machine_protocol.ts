import type { resolveRunnerIoConfig } from '../../runner/lib/io_config';
import type { WasmIrSimulator } from './wasm_ir_simulator';

export type IoConfig = ReturnType<typeof resolveRunnerIoConfig>;

export interface MachineInit {
  preset: Record<string, unknown>;
  baseURL: string;
  names: string[];
  clocks: string[];
  transferChunkBytes?: number;
  traceEnabled?: boolean;
}

export interface MachineMetadata {
  backend: string;
  features: Record<string, boolean>;
  runner: ReturnType<WasmIrSimulator['runner_kind']>;
  runnerMode: boolean;
  memoryMode: ReturnType<WasmIrSimulator['memory_mode']>;
  inputNames: string[];
  outputNames: string[];
  names: string[];
  registers: number;
  signalCount: number;
  clocks: [string, string][];
  io: { enabled: boolean; ioConfig: IoConfig; baseRomBytes: Uint8Array | null };
  watches: string[];
  log: string[];
}

export interface Breakpoint { name: string; value: bigint }
export interface Advance {
  type: 'advance';
  count: number;
  clock: string | null;
  key?: number;
  breakpoints?: Breakpoint[];
}

export interface Execution {
  cycles_run: number;
  key_cleared: boolean;
  speaker_toggles: number;
  text_dirty: boolean;
  hit?: { signal: string; value: bigint };
}

export interface Snapshot {
  signals: Uint32Array;
  trace: { enabled: boolean; changes: number; vcd: string };
}

export type MachineCommand =
  | { type: 'boot' }
  | { type: 'reset'; releaseCycles?: number }
  | { type: 'trace'; action: 'start' | 'stop' | 'clear' }
  | { type: 'vcd' }
  | Advance;

export interface MachineResult {
  metadata?: MachineMetadata;
  vcd?: string;
  snapshot?: Snapshot;
  execution?: Execution;
}
