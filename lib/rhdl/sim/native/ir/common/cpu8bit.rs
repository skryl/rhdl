//! Shared 8-bit CPU state, memory and reset semantics for all native and WASM engines.
use std::collections::HashMap;

use crate::core::CoreSimulator;

/// 8-bit CPU specific extension state
pub struct Cpu8BitExtension {
    /// Unified 64KB memory
    pub memory: Vec<u8>,
    /// ROM protection mask (true = protected)
    pub rom_mask: Vec<bool>,
    /// Signal indices for memory bridging
    pub mem_addr_idx: usize,
    pub mem_data_in_idx: usize,
    pub mem_data_out_idx: usize,
    pub mem_write_en_idx: usize,
    pub clk_idx: usize,
    pc_idx: Option<usize>,
    reset_vector: u16,
}

impl Cpu8BitExtension {
    /// Create 8-bit CPU extension by detecting signal indices from the simulator
    pub fn new(core: &CoreSimulator) -> Self {
        let name_to_idx = &core.name_to_idx;

        Self {
            memory: vec![0u8; 64 * 1024],
            rom_mask: vec![false; 64 * 1024],
            mem_addr_idx: *name_to_idx.get("mem_addr").unwrap_or(&0),
            mem_data_in_idx: *name_to_idx.get("mem_data_in").unwrap_or(&0),
            mem_data_out_idx: *name_to_idx.get("mem_data_out").unwrap_or(&0),
            mem_write_en_idx: *name_to_idx.get("mem_write_en").unwrap_or(&0),
            clk_idx: *name_to_idx.get("clk").unwrap_or(&0),
            pc_idx: name_to_idx
                .get("pc_reg__q_q")
                .or_else(|| name_to_idx.get("pc_reg__q"))
                .copied(),
            reset_vector: 0,
        }
    }

    /// Check if the simulator has 8-bit CPU specific signals
    pub fn is_cpu8bit_ir(name_to_idx: &HashMap<String, usize>) -> bool {
        name_to_idx.contains_key("mem_addr")
            && name_to_idx.contains_key("mem_data_in")
            && name_to_idx.contains_key("mem_data_out")
            && name_to_idx.contains_key("mem_write_en")
            && name_to_idx.contains_key("mem_read_en")
            && name_to_idx.contains_key("pc_out")
            && name_to_idx.contains_key("state_out")
            && name_to_idx.contains_key("halted")
    }

    /// Load memory data at offset, optionally marking as ROM
    pub fn load_memory(&mut self, data: &[u8], offset: usize, is_rom: bool) {
        if offset >= self.memory.len() {
            return;
        }
        let end = (offset + data.len()).min(self.memory.len());
        let len = end.saturating_sub(offset);
        if len == 0 {
            return;
        }

        self.memory[offset..end].copy_from_slice(&data[..len]);
        if is_rom {
            for addr in offset..end {
                self.rom_mask[addr] = true;
            }
        }
    }

    /// Read from memory with 16-bit wrapping
    pub fn read_memory(&self, addr: usize) -> u8 {
        self.memory[addr & 0xFFFF]
    }

    /// Write to memory (respects ROM protection)
    pub fn write_memory(&mut self, addr: usize, data: u8) {
        let idx = addr & 0xFFFF;
        if !self.rom_mask[idx] {
            self.memory[idx] = data;
        }
    }

    pub fn set_reset_vector(&mut self, value: u16) -> bool {
        self.reset_vector = value;
        self.pc_idx.is_some()
    }

    pub fn reset_core(&self, core: &mut CoreSimulator) {
        if let Some(idx) = self.pc_idx {
            core.poke_by_idx(idx, u64::from(self.reset_vector));
            core.evaluate();
        }
    }
}
