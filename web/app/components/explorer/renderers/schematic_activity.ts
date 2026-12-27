import type { RenderList, RenderNet, RenderPin, RenderWire } from '../lib/types';

// Both ends keep the same order until ELK supplies a new layout. The
// activity flags are the only fields that change during simulation.
export class SchematicActivity {
  private readonly elements: (RenderNet | RenderPin | RenderWire)[];

  constructor(readonly layout: RenderList) {
    this.elements = [...layout.nets, ...layout.pins, ...layout.wires];
  }

  snapshot(): Uint8Array {
    const flags = new Uint8Array(this.elements.length);
    for (let i = 0; i < flags.length; i++) {
      const element = this.elements[i];
      flags[i] = (element.active ? 1 : 0) | (element.toggled ? 2 : 0) | (element.selected ? 4 : 0);
    }
    return flags;
  }

  apply(flags: Uint8Array) {
    if (flags.length !== this.elements.length) throw new Error('Schematic activity does not match layout');
    for (let i = 0; i < flags.length; i++) {
      const element = this.elements[i];
      element.active = !!(flags[i] & 1);
      element.toggled = !!(flags[i] & 2);
      element.selected = !!(flags[i] & 4);
    }
  }
}
