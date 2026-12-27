import { WorkerChannel } from './worker_channel';
import type { SimulationSource } from './simulation_worker';
import type {
  Advance, MachineCommand, MachineInit, MachineMetadata, MachineResult, Snapshot, UartTail
} from './machine_protocol';

// Read-only, synchronous inspection of the last accepted hardware boundary.
// All operations that change the design are ordered commands to the worker.
export class WorkerSimulator {
  private readonly channel: WorkerChannel<MachineInit, MachineCommand, MachineResult>;
  private readonly slots = new Map<string, number>();
  private readonly clocks = new Map<string, string>();
  private metadata!: MachineMetadata;
  private latest!: Snapshot;
  private live = '';
  private uart: UartTail = { length: 0, bytes: new Uint8Array() };
  private input: number[] = [];
  private stopped = false;
  private resetEpoch = 0;
  private advancing?: Promise<MachineResult>;
  get generation() { return this.resetEpoch; }
  get closed() { return this.stopped; }
  get pendingAdvance() { return this.advancing; }

  constructor(source: SimulationSource, init: MachineInit, failed: (error: Error) => void) {
    this.channel = new WorkerChannel('./assets/pkg/simulation_worker.js', source, init, error => {
      this.stopped = true;
      failed(error);
    });
  }

  private async execute(command: MachineCommand) {
    if (command.type !== 'input') this.flushInput();
    const reply = await this.channel.request(command);
    if (this.stopped) throw new Error('Simulation worker closed');
    if (command.type === 'reset' || (command.type === 'trace' && command.action === 'clear')) this.live = '';
    if (reply.snapshot) {
      this.latest = reply.snapshot;
      if (reply.snapshot.uart) this.uart = reply.snapshot.uart;
      this.live += this.latest.trace.vcd;
    }
    return reply;
  }

  async boot() {
    const { metadata } = await this.execute({ type: 'boot' });
    if (!metadata || !this.latest) throw new Error('Missing simulation worker metadata');
    this.metadata = metadata;
    metadata.names.forEach((name, index) => this.slots.set(name, index));
    for (const [name, mode] of metadata.clocks) this.clocks.set(name, mode);
    return metadata;
  }

  async advance(batch: Omit<Advance, 'type'>) {
    const pending = this.advancing = this.execute({ type: 'advance', ...batch });
    try {
      const { execution } = await pending;
      if (!execution?.cycles_run) throw new Error('Simulation worker did not advance');
      return execution;
    } finally {
      if (this.advancing === pending) this.advancing = undefined;
    }
  }

  async reset(releaseCycles?: number) {
    // Invalidate any multipart step immediately, before its outstanding
    // fragment can schedule work behind this reset.
    this.resetEpoch++;
    await this.io({ type: 'reset', releaseCycles });
  }

  // Optional UI operations can outlive the runner that requested them.
  // A rejected request on a closed channel has already been reported or
  // intentionally cancelled by the user switching machines.
  private async io(command: MachineCommand): Promise<MachineResult> {
    try {
      return await this.execute(command);
    } catch (error) {
      if (this.stopped) return {};
      throw error;
    }
  }

  queueInput(byte: number) {
    this.input.push(byte);
    // Paste events deliver an entire line in one task. Flush earlier if
    // another operation needs to see those bytes before the next task.
    if (this.input.length === 1) queueMicrotask(() => this.flushInput());
  }

  private flushInput() {
    if (!this.input.length || this.stopped) return;
    const bytes = Uint8Array.from(this.input);
    this.input = [];
    void this.io({ type: 'input', bytes });
  }

  readScreen(start: number, length: number, mapped: boolean) {
    const page = this.latest.screens?.find(region => region.start === start && region.mapped === mapped);
    return page?.bytes.subarray(0, length) ?? new Uint8Array();
  }

  mappedSound() { return this.latest.sound; }
  runner_riscv_uart_tx_len() { return this.uart.length; }
  runner_riscv_uart_tx_bytes(offset: number, length: number) {
    const start = offset - (this.uart.length - this.uart.bytes.length);
    return this.uart.bytes.subarray(Math.max(0, start), Math.max(0, start + length));
  }

  async memory_read(offset: number, length: number, { mapped = true, addressSpace = 0 } = {}) {
    const reply = await this.io({ type: 'read', offset, length, mapped, addressSpace });
    return reply.bytes ?? new Uint8Array();
  }

  async memory_write_byte(address: number, value: number, { mapped = true } = {}) {
    return !!(await this.io({ type: 'write', address, value, mapped })).ok;
  }

  async memory_load(bytes: Uint8Array, offset = 0) {
    return !!(await this.io({ type: 'load', offset, bytes, rom: false })).ok;
  }

  async runner_load_rom(bytes: Uint8Array, offset = 0) {
    return !!(await this.io({ type: 'load', offset, bytes, rom: true })).ok;
  }

  async runner_set_reset_vector(address: number) {
    return !!(await this.io({ type: 'resetVector', address })).ok;
  }

  get features() { return this.metadata.features; }
  runner_kind() { return this.metadata.runner; }
  runner_mode() { return this.metadata.runnerMode; }
  memory_mode() { return this.metadata.memoryMode; }
  input_names() { return this.metadata.inputNames; }
  output_names() { return this.metadata.outputNames; }
  signal_count() { return this.metadata.signalCount; }
  reg_count() { return this.metadata.registers; }
  clock_mode(name: string) { return this.clocks.get(name) ?? 'unknown'; }
  has_signal(name: string) { return this.slots.has(name); }
  get_signal_idx(name: string) { return this.slots.get(name) ?? -1; }
  peek(name: string) { return this.peek_by_idx(this.get_signal_idx(name)); }
  peek_by_idx(slot: number) { return this.latest.signals[slot] ?? 0; }

  async setTrace(action: 'start' | 'stop' | 'clear') {
    await this.execute({ type: 'trace', action });
  }

  async trace_to_vcd() {
    return (await this.execute({ type: 'vcd' })).vcd ?? '';
  }

  trace_enabled() { return this.latest.trace.enabled; }
  trace_change_count() { return this.latest.trace.changes; }
  // The session traces all available signals. A watch only selects a view.
  trace_add_signal(name: string) { return this.has_signal(name); }
  trace_take_live_vcd() {
    const chunk = this.live;
    this.live = '';
    return chunk;
  }

  destroy() {
    this.stopped = true;
    this.channel.destroy();
  }
}
