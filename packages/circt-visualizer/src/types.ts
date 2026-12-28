export type UnknownRecord = Record<string, unknown>;

export interface HighlightedSignal {
  signalName: string | null;
  liveName: string | null;
}

export interface SchematicElement {
  data: UnknownRecord;
  classes: string;
}

export interface RenderPoint {
  x: number;
  y: number;
}

export interface RenderSymbol {
  id: string;
  label?: string;
  type?: string;
  componentId?: string;
  path?: string;
  direction?: string;
  signalName?: string;
  liveName?: string;
  classes?: string;
  x?: number;
  y?: number;
  width?: number;
  height?: number;
}

export interface RenderPin {
  id: string;
  type?: string;
  label?: string;
  symbolId?: string;
  side?: string;
  order?: number;
  direction?: string;
  signalName?: string;
  liveName?: string;
  valueKey?: string;
  signalWidth?: number;
  bus?: boolean;
  classes?: string;
  x?: number;
  y?: number;
  width?: number;
  height?: number;
  active?: boolean;
  toggled?: boolean;
  selected?: boolean;
}

export interface RenderNet {
  id: string;
  type?: string;
  label?: string;
  signalName?: string;
  liveName?: string;
  valueKey?: string;
  signalWidth?: number;
  group?: string;
  bus?: boolean;
  classes?: string;
  x?: number;
  y?: number;
  width?: number;
  height?: number;
  active?: boolean;
  toggled?: boolean;
  selected?: boolean;
}

export interface RenderWire {
  id: string;
  sourceId?: string;
  targetId?: string;
  signalName?: string;
  liveName?: string;
  valueKey?: string;
  signalWidth?: number;
  direction?: string;
  kind?: string;
  segment?: string;
  netId?: string;
  bus?: boolean;
  bidir?: boolean;
  classes?: string;
  active?: boolean;
  toggled?: boolean;
  selected?: boolean;
  bendPoints?: RenderPoint[];
}

export interface RenderList {
  symbols: RenderSymbol[];
  pins: RenderPin[];
  nets: RenderNet[];
  wires: RenderWire[];
  byId: Map<string, unknown>;
}

export interface GraphViewport {
  x: number;
  y: number;
  scale: number;
}

export interface SpatialIndex {
  queryPoint: (x: number, y: number) => RenderSymbol | RenderPin | RenderNet | null;
}

export interface ThemePalette {
  componentBg: string;
  componentBorder: string;
  componentText: string;
  pinBg: string;
  pinBorder: string;
  netBg: string;
  netBorder: string;
  netText: string;
  ioBg: string;
  ioBorder: string;
  ioText?: string;
  opBg: string;
  opBorder?: string;
  opText?: string;
  memoryBg: string;
  memoryBorder?: string;
  wire: string;
  wireActive: string;
  wireToggle: string;
  selected: string;
}

export interface ElementColorResult {
  fill?: string;
  stroke: string;
  text?: string;
  strokeWidth: number;
}

export function asRecord(value: unknown): UnknownRecord | null {
  return value !== null && typeof value === 'object' ? (value as UnknownRecord) : null;
}
