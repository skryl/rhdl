// Portable checkpoints of the handwritten Game Boy at a runner batch boundary.
// Only circuit values and the host bus state are saved. ROM bytes are supplied
// separately. Scratch registers are resampled on the next edge.
use super::{CoreSimulator, GameBoyExtension, GbLcdState, GbState};

include!("gameboy_checkpoint.rs");

impl GameBoyExtension {
    // This format covers narrow signals, byte-addressed memories and one-bit
    // clocks. Reject a different design instead of truncating wider values.
    pub fn checkpoint_len(&self, core: &CoreSimulator) -> Option<usize> {
        if self.ports.speedup.is_none() || core.widths.iter().any(|&width| width > 32) {
            return None;
        }
        let ram_len = checked_ram_len(core)?;
        Some(
            HEADER
                + 4 * core.signal_count()
                + ram_len
                + core.prev_clock_values.len()
                + self.vram.len()
                + self.wram.len()
                + self.zpram.len()
                + self.framebuffer.len(),
        )
    }

    pub fn save_checkpoint(&self, core: &CoreSimulator) -> Option<Vec<u8>> {
        let mut out = Vec::with_capacity(self.checkpoint_len(core)?);
        out.resize(HEADER, 0);
        self.state.write_header(MAGIC, &mut out);
        for &pin in &core.signals[..core.signal_count()] {
            out.extend_from_slice(&u32::try_from(pin).ok()?.to_le_bytes());
        }
        for &byte in memory_cells(core).chain(&core.prev_clock_values) {
            out.push(u8::try_from(byte).ok()?);
        }
        for array in [&self.vram, &self.wram, &self.zpram, &self.framebuffer] {
            out.extend_from_slice(array);
        }
        Some(out)
    }

    pub fn load_checkpoint(&mut self, core: &mut CoreSimulator, data: &[u8]) -> Option<()> {
        if data.len() != self.checkpoint_len(core)? {
            return None;
        }
        let state = GbState::read_header(MAGIC, data)?;
        let count = core.signal_count();
        let (pins, rest) = data[HEADER..].split_at(4 * count);
        let (ram, rest) = rest.split_at(checked_ram_len(core)?);
        let (clocks, mut rest) = rest.split_at(core.prev_clock_values.len());
        let words = pins
            .chunks_exact(4)
            .map(|word| u32::from_le_bytes(word.try_into().unwrap()) as u128);
        if words
            .clone()
            .zip(&core.widths)
            .any(|(word, &width)| word >> width != 0)
            || clocks.iter().any(|&value| value > 1)
            || rest[rest.len() - self.framebuffer.len()..]
                .iter()
                .any(|&shade| shade > 3)
        {
            return None;
        }
        self.state = state;
        for (slot, value) in core.signals[..count].iter_mut().zip(words) {
            *slot = value;
        }
        for (cell, &byte) in memory_cells_mut(core).zip(ram) {
            *cell = byte.into();
        }
        for (slot, &clock) in core.prev_clock_values.iter_mut().zip(clocks) {
            *slot = clock.into();
        }
        for array in [
            &mut self.vram,
            &mut self.wram,
            &mut self.zpram,
            &mut self.framebuffer,
        ] {
            let (src, tail) = rest.split_at(array.len());
            array.copy_from_slice(src);
            rest = tail;
        }
        Some(())
    }
}
