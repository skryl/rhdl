// Pack each shade as RRGGBBAA. DataView writes those bytes in that order
// on any host and accepts an ImageData subview at any byte offset.
const PALETTE = Uint32Array.of(0xddeda7ff, 0x99bc70ff, 0x486f53ff, 0x16302eff);

export function paintGameBoyLcd(pixels: Uint8Array, rgba: Uint8ClampedArray): void {
  const output = new DataView(rgba.buffer, rgba.byteOffset, rgba.byteLength);
  for (let i = 0; i < pixels.length; i++) {
    output.setUint32(i * 4, PALETTE[pixels[i] & 3]);
  }
}
