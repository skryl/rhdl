const PALETTE = [
  [221, 237, 167],
  [153, 188, 112],
  [72, 111, 83],
  [22, 48, 46]
] as const;

export function paintGameBoyLcd(pixels: Uint8Array, rgba: Uint8ClampedArray): void {
  for (let i = 0, offset = 0; i < pixels.length; i++, offset += 4) {
    const shade = PALETTE[pixels[i] & 3];
    rgba[offset] = shade[0];
    rgba[offset + 1] = shade[1];
    rgba[offset + 2] = shade[2];
    rgba[offset + 3] = 255;
  }
}
