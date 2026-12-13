//! 8-bit CPU standalone simulation extension for IR Interpreter
//!
//! Provides batched cycle execution with internal memory bridging for the
//! examples/8bit CPU (mem_addr/mem_data_in/mem_data_out bus).

use crate::core::CoreSimulator;
use crate::signal_value::SignalValue;

#[path = "../../../../common/cpu8bit.rs"]
mod state;
pub use state::Cpu8BitExtension;

impl Cpu8BitExtension {
    /// Run batched CPU cycles with internal memory bridging
    pub fn run_cycles(&mut self, core: &mut CoreSimulator, n: usize) -> usize {
        let num_clocks = core.prev_clock_values.len();

        for _ in 0..n {
            // Falling edge first so combinational memory address/write outputs settle.
            for i in 0..num_clocks {
                core.prev_clock_values[i] = 1;
            }
            unsafe {
                *core.signals.get_unchecked_mut(self.clk_idx) = 0;
            }
            core.evaluate();

            // Bridge memory for this cycle.
            let addr = unsafe { *core.signals.get_unchecked(self.mem_addr_idx) } as usize & 0xFFFF;
            let write_en = unsafe { *core.signals.get_unchecked(self.mem_write_en_idx) } != 0;

            if write_en {
                if !unsafe { *self.rom_mask.get_unchecked(addr) } {
                    let data = unsafe { *core.signals.get_unchecked(self.mem_data_out_idx) } as u8;
                    unsafe {
                        *self.memory.get_unchecked_mut(addr) = data;
                    }
                }
            }

            let data_in = unsafe { *self.memory.get_unchecked(addr) } as SignalValue;
            unsafe {
                *core.signals.get_unchecked_mut(self.mem_data_in_idx) = data_in;
            }

            // Rising edge captures sequential state.
            for i in 0..num_clocks {
                core.prev_clock_values[i] = 0;
            }
            unsafe {
                *core.signals.get_unchecked_mut(self.clk_idx) = 1;
            }
            core.tick_forced();
        }

        n
    }
}
