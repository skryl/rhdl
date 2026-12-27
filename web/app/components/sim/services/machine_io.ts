// Keep address arithmetic in JS numbers. Bitwise masking would truncate
// a RISC-V address space of 2^32 bytes to zero.
export function readMemoryWindow(
  read: (address: number, length: number) => Uint8Array,
  start: number, length: number, addressSpace: number
) {
  const bytes = new Uint8Array(length);
  let addr = start % addressSpace;
  for (let cursor = 0; cursor < length;) {
    const count = Math.min(length - cursor, addressSpace - addr);
    const chunk = read(addr, count);
    if (chunk?.length) bytes.set(chunk.subarray(0, count), cursor);
    cursor += count;
    addr = 0;
  }
  return bytes;
}

interface TextPage {
  start?: number;
  width?: number;
  height?: number;
  rowStride?: number;
  rowLayout?: string;
}

function numberOr(value: unknown, fallback: number) {
  const parsed = Number.parseInt(String(value), 10);
  return Number.isFinite(parsed) ? parsed : fallback;
}

// The three groups of eight rows occupy the same 1 KiB text page.
// Within a group the next line starts 128 bytes later.
export function apple2TextLineAddress(row: number) {
  return 0x400 + (row % 8) * 0x80 + Math.floor(row / 8) * 0x28;
}

export function screenLayout(text: TextPage, mode: string) {
  const width = Math.max(1, numberOr(text.width, 40));
  const height = Math.max(1, numberOr(text.height, 24));
  const rowStride = Math.max(width, numberOr(text.rowStride, width));
  const rowLayout = text.rowLayout || (mode === 'apple2' ? 'apple2' : 'linear');
  const dumpStart = numberOr(text.start, 0x400);
  const dumpLength = rowLayout === 'apple2'
    ? Math.max(0x400, apple2TextLineAddress(Math.ceil(height / 8) * 8 - 1) + width - dumpStart)
    : rowStride * height;
  return { width, height, rowStride, rowLayout, dumpStart, dumpLength };
}

interface MappedKeyboard {
  dataAddr?: number | null;
  strobeAddr?: number | null;
  strobeValue?: number;
  strobeClearValue?: number | null;
}

export function writeMappedKey(
  write: (address: number, value: number) => void, config: MappedKeyboard, key: number
) {
  const data = numberOr(config.dataAddr, -1);
  if (data >= 0) write(data & 0xffff, key & 0xff);
  const strobe = numberOr(config.strobeAddr, -1);
  if (strobe < 0) return;
  write(strobe & 0xffff, numberOr(config.strobeValue, 1) & 0xff);
  const clear = numberOr(config.strobeClearValue, NaN);
  if (Number.isFinite(clear)) write(strobe & 0xffff, clear & 0xff);
}
