//! 8-bit CPU standalone simulation extension for IR Compiler
//!
//! Provides batched cycle execution with internal memory bridging for the
//! examples/8bit CPU (mem_addr/mem_data_in/mem_data_out bus).

use crate::core::CoreSimulator;

#[path = "../../../../common/cpu8bit.rs"]
mod state;
pub use state::Cpu8BitExtension;

impl Cpu8BitExtension {
    /// Run batched CPU cycles with internal memory bridging
    pub fn run_cycles(&mut self, core: &mut CoreSimulator, n: usize) -> usize {
        if !core.compiled {
            return 0;
        }

        for _ in 0..n {
            // Drive low and evaluate so bus outputs settle.
            if self.clk_idx < core.signals.len() {
                core.signals[self.clk_idx] = 0;
            }
            core.evaluate();

            // Bridge memory for this cycle.
            let addr = core
                .signals
                .get(self.mem_addr_idx)
                .copied()
                .unwrap_or(0) as usize
                & 0xFFFF;
            let write_en = core
                .signals
                .get(self.mem_write_en_idx)
                .copied()
                .unwrap_or(0)
                != 0;

            if write_en && !self.rom_mask[addr] {
                let data = (core
                    .signals
                    .get(self.mem_data_out_idx)
                    .copied()
                    .unwrap_or(0)
                    & 0xFF) as u8;
                self.memory[addr] = data;
            }

            if self.mem_data_in_idx < core.signals.len() {
                core.signals[self.mem_data_in_idx] = self.memory[addr] as u128;
            }

            // Force rising edge and tick.
            if self.clk_idx < core.signals.len() {
                core.signals[self.clk_idx] = 1;
            }
            core.tick();
        }

        n
    }
}
