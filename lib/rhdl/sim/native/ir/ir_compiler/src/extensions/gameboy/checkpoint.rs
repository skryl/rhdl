// Portable checkpoints of the handwritten Game Boy at a runner batch boundary.
// Only circuit values and the host bus state are saved. ROM bytes are supplied
// separately. Scratch registers are resampled on the next edge.
use super::{CoreSimulator, GameBoyExtension, GbLcdState, GbState};

const MAGIC: &[u8; 4] = b"GBS\x01";
const HEADER: usize = 4 + 8 + 8; // magic, bus fields, little-endian frame counter

impl GameBoyExtension {
    // This format covers narrow signals, byte-addressed memories and one-bit
    // clocks. Reject a different design instead of truncating wider values.
    pub fn checkpoint_len(&self, core: &CoreSimulator) -> Option<usize> {
        if self.ports.speedup.is_none()
            || core.widths.iter().any(|&width| width > 32)
            || core.ir.memories.iter().any(|mem| mem.width != 8)
        {
            return None;
        }
        let ram_len = core.signals.len() - core.signal_count();
        Some(HEADER + 4 * core.signal_count() + ram_len + core.prev_clock_values.len()
             + self.vram.len() + self.wram.len() + self.zpram.len() + self.framebuffer.len())
    }

    pub fn save_checkpoint(&self, core: &CoreSimulator) -> Option<Vec<u8>> {
        let mut out = Vec::with_capacity(self.checkpoint_len(core)?);
        let lcd = self.state.lcd;
        out.extend_from_slice(MAGIC);
        out.extend_from_slice(&[
            lcd.x as u8, lcd.y as u8, lcd.prev_clkena as u8, lcd.prev_vsync as u8,
            self.state.bank_low, self.state.bank_high, self.state.banking_mode, self.state.clock_phase,
        ]);
        out.extend_from_slice(&lcd.frame_count.to_le_bytes());
        let (pins, ram) = core.signals.split_at(core.signal_count());
        for &pin in pins {
            out.extend_from_slice(&u32::try_from(pin).ok()?.to_le_bytes());
        }
        for &byte in ram.iter().chain(&core.prev_clock_values) {
            out.push(u8::try_from(byte).ok()?);
        }
        for array in [&self.vram, &self.wram, &self.zpram, &self.framebuffer] {
            out.extend_from_slice(array);
        }
        Some(out)
    }

    pub fn load_checkpoint(&mut self, core: &mut CoreSimulator, data: &[u8]) -> Option<()> {
        if data.len() != self.checkpoint_len(core)? || !data.starts_with(MAGIC) {
            return None;
        }
        let lcd = GbLcdState {
            x: data[4].into(), y: data[5].into(),
            prev_clkena: data[6].into(), prev_vsync: data[7].into(),
            frame_count: u64::from_le_bytes(data[12..HEADER].try_into().ok()?),
        };
        // Validate the entire input before mutating the running simulation.
        if lcd.x >= 160 || lcd.y > 144 || lcd.prev_clkena > 1 || lcd.prev_vsync > 1
            || lcd.frame_count > u32::MAX.into() || data[8] > 31 || data[9] > 3
            || data[10] > 1 || data[11] > 7
        {
            return None;
        }
        let count = core.signal_count();
        let (pins, rest) = data[HEADER..].split_at(4 * count);
        let (ram, rest) = rest.split_at(core.signals.len() - count);
        let (clocks, mut rest) = rest.split_at(core.prev_clock_values.len());
        let words = pins.chunks_exact(4).map(|word| u32::from_le_bytes(word.try_into().unwrap()) as u128);
        if words.clone().zip(&core.widths).any(|(word, &width)| word >> width != 0)
            || clocks.iter().any(|&value| value > 1)
            || rest[rest.len() - self.framebuffer.len()..].iter().any(|&shade| shade > 3)
        {
            return None;
        }
        self.state = GbState {
            lcd, bank_low: data[8], bank_high: data[9], banking_mode: data[10], clock_phase: data[11],
        };
        for (slot, value) in core.signals.iter_mut().zip(words.chain(ram.iter().copied().map(u128::from))) {
            *slot = value;
        }
        for (slot, &clock) in core.prev_clock_values.iter_mut().zip(clocks) {
            *slot = clock.into();
        }
        for array in [&mut self.vram, &mut self.wram, &mut self.zpram, &mut self.framebuffer] {
            let (src, tail) = rest.split_at(array.len());
            array.copy_from_slice(src);
            rest = tail;
        }
        Some(())
    }
}
