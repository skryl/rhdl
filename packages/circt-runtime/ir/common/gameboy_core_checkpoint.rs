// Portable checkpoints of the handwritten Game Boy at a runner batch boundary.
// Only circuit values and the host bus state are saved. ROM bytes are supplied
// separately. Scratch registers are resampled on the next edge.
use super::{CoreSimulator, GameBoyExtension, GbLcdState, GbState};

include!("gameboy_checkpoint.rs");

// Each signal occupies ceil(width / 8) little-endian bytes. In particular,
// the handheld exposes 64-bit save-state buses and a 129-bit cheat-code pin.
// Work through the engines' word API so their high-word storage stays in sync.
fn pin_bytes(core: &CoreSimulator) -> Option<usize> {
    core.widths.iter().try_fold(0usize, |len, &width| {
        len.checked_add(width.div_ceil(8))
    })
}

impl GameBoyExtension {
    pub fn checkpoint_len(&self, core: &CoreSimulator) -> Option<usize> {
        self.ports.speedup?;
        let ram_len = checked_ram_len(core)?;
        Some(
            HEADER
                + pin_bytes(core)?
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
        for (pin, &width) in core.widths.iter().enumerate() {
            let len = width.div_ceil(8);
            for word in 0..len.div_ceil(8) {
                let bytes = core.peek_word_by_idx(pin, word).to_le_bytes();
                out.extend_from_slice(&bytes[..(len - word * 8).min(8)]);
            }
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
        let (pins, rest) = data[HEADER..].split_at(pin_bytes(core)?);
        let (ram, rest) = rest.split_at(checked_ram_len(core)?);
        let (clocks, mut rest) = rest.split_at(core.prev_clock_values.len());
        let mut offset = 0;
        for &width in &core.widths {
            offset += width.div_ceil(8);
            if width % 8 != 0 && pins[offset - 1] >> (width % 8) != 0 {
                return None;
            }
        }
        if clocks.iter().any(|&value| value > 1)
            || rest[rest.len() - self.framebuffer.len()..]
                .iter()
                .any(|&shade| shade > 3)
        {
            return None;
        }
        self.state = state;
        let mut cursor = 0;
        for pin in 0..core.widths.len() {
            let end = cursor + core.widths[pin].div_ceil(8);
            for (word, chunk) in pins[cursor..end].chunks(8).enumerate() {
                let mut bytes = [0; 8];
                bytes[..chunk.len()].copy_from_slice(chunk);
                core.poke_word_by_idx(pin, word, u64::from_le_bytes(bytes));
            }
            cursor = end;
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
