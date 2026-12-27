import { parseIrMeta } from '../../../core/lib/ir_meta_utils';

interface PinReader {
  input_names(): string[];
  output_names(): string[];
  get_signal_idx(name: string): number;
  signal_width(name: string): number | null;
  peek_by_idx(index: number): number;
}

interface Pin {
  name: string;
  index: number;
  width: number;
  id: string;
  previous?: number;
}

// Precompiled boards expose a fixed set of external pins, but no native
// VCD stream. One capture is one published sample, not one hardware edge.
export class SampledPinTrace {
  private active = false;
  changes = 0;
  private timescale = '1ns';
  private moduleName = 'rhdl_top';
  private selected = new Set<string>();
  private names?: Set<string>;
  private pins?: Pin[];
  private records: string[] = [];
  private cursor = 0;

  constructor(private readonly reader: PinReader, private readonly ir: string) {}

  private get ports() {
    return this.names ??= new Set([...this.reader.input_names(), ...this.reader.output_names()]);
  }

  // Apple II and RISC-V provide port indices but depend on the IR for
  // widths. Resolve this metadata only when capture is explicitly started.
  private resolvePins() {
    let widths: Map<string, number> | undefined;
    return Array.from(this.ports, (name, n) => {
      const index = this.reader.get_signal_idx(name);
      const width = this.reader.signal_width(name) ?? (widths ??= parseIrMeta(this.ir).widths).get(name);
      if (index < 0 || !width || width > 32 || !Number.isInteger(width) || /\s/.test(name)) {
        throw new Error('Cannot trace board pin ' + name);
      }
      return { name, index, width, id: 'p' + n };
    });
  }

  start() {
    this.pins ??= this.resolvePins();
    this.active = this.pins.length > 0;
    return this.active;
  }

  get enabled() { return this.active; }
  stop() { this.active = false; }

  setTimescale(timescale: string) {
    if (!/^(?:1|10|100)(?:s|ms|us|ns|ps|fs)$/.test(timescale) || this.records.length) return false;
    this.timescale = timescale;
    return true;
  }

  setModuleName(name: string) {
    if (!/^[a-zA-Z_][\w$]*$/.test(name) || this.records.length) return false;
    this.moduleName = name;
    return true;
  }

  add(name: string) {
    if (!this.ports.has(name)) return false;
    this.selected.add(name);
    return true;
  }

  addMatching(pattern: string) {
    let count = 0;
    for (const name of this.ports) {
      if (name.includes(pattern) && this.add(name)) count++;
    }
    return count;
  }

  get count() { return this.selected.size; }

  clearSignals() {
    this.selected.clear();
    for (const pin of this.pins ?? []) pin.previous = undefined;
  }

  clear() {
    this.records = [];
    this.cursor = 0;
    this.changes = 0;
    for (const pin of this.pins ?? []) pin.previous = undefined;
  }

  private header(pins: Pin[]) {
    // Declare every available pin up front so watches can change during
    // a run without inserting new declarations in the VCD data section.
    return [
      '$comment One tick per sample at capture start or a batch boundary. $end',
      '$timescale ' + this.timescale + ' $end',
      '$scope module ' + this.moduleName + ' $end',
      ...pins.map(pin => '$var wire ' + pin.width + ' ' + pin.id + ' ' + pin.name + ' $end'),
      '$upscope $end',
      '$enddefinitions $end',
      ''
    ].join('\n');
  }

  capture() {
    if (!this.active || !this.pins) return;
    let record = this.records.length ? '' : this.header(this.pins);
    record += '#' + this.records.length + '\n';
    for (const pin of this.pins) {
      if (!this.selected.has(pin.name)) continue;
      const value = this.reader.peek_by_idx(pin.index) >>> 0;
      if (pin.previous === value) continue;
      pin.previous = value;
      this.changes++;
      record += pin.width === 1
        ? value + pin.id + '\n'
        : 'b' + value.toString(2).padStart(pin.width, '0') + ' ' + pin.id + '\n';
    }
    this.records.push(record);
  }

  takeLive() {
    if (this.cursor === this.records.length) return '';
    const delta = this.records.slice(this.cursor).join('');
    this.cursor = this.records.length;
    return delta;
  }

  toVcd() { return this.records.join(''); }
}
