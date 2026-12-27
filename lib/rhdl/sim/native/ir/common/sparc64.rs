//! SPARC64 `s1_top` native runner extension shared by the three native IR backends.
//!
//! This bridges the imported `s1_top` Wishbone master interface to sparse
//! flash/DRAM backing stores using a deterministic one-cycle ACK response.

use std::collections::HashMap;

use crate::core::CoreSimulator;
use serde::Serialize;

const MAILBOX_STATUS: u64 = 0x1000;
const FLASH_BOOT_BASE: u64 = 0x0000_0003_FFFF_C000;
// The W1 Wishbone slave-1 decoder matches bits 63:23, leaving an 8 MiB
// boot PROM window. Map it to the image loaded at the existing ROM ABI base.
const POWER_ON_PROM_BASE: u64 = 0xff_f000_0000;
const POWER_ON_PROM_SIZE: u64 = 1 << 23;
const PHYSICAL_ADDR_MASK: u64 = (1u64 << 59) - 1;
const FAST_DRAM_LIMIT: usize = 16 * 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Sparc64WishboneRequest {
    pub write: bool,
    pub addr: u64,
    pub data: u64,
    pub sel: u8,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
pub struct Sparc64WishboneTraceEvent {
    pub cycle: u64,
    pub op: &'static str,
    pub addr: u64,
    pub sel: u8,
    pub write_data: Option<u64>,
    pub read_data: Option<u64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
pub struct Sparc64Fault {
    pub cycle: u64,
    pub op: &'static str,
    pub addr: u64,
    pub sel: u8,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct PendingResponse {
    request: Sparc64WishboneRequest,
    read_data: u64,
    unmapped: bool,
}

pub struct Sparc64Extension {
    pub flash: HashMap<u64, u8>,
    pub memory: Vec<u8>,
    pub memory_sparse: HashMap<u64, u8>,
    pub trace: Vec<Sparc64WishboneTraceEvent>,
    pub unmapped_accesses: Vec<Sparc64Fault>,

    clk_idx: usize,
    rst_idx: usize,
    eth_irq_idx: usize,
    ack_idx: usize,
    data_i_idx: usize,
    cycle_o_idx: usize,
    strobe_o_idx: usize,
    we_o_idx: usize,
    addr_o_idx: usize,
    data_o_idx: usize,
    sel_o_idx: usize,

    pending_response: Option<PendingResponse>,
    deferred_request: Option<Sparc64WishboneRequest>,
    protected_dram_limit: u64,
    reset_cycles_remaining: usize,
    cycle_count: u64,
}

impl Sparc64Extension {
    pub fn new(core: &CoreSimulator) -> Self {
        let n = &core.name_to_idx;

        Self {
            flash: HashMap::new(),
            memory: Vec::new(),
            memory_sparse: HashMap::new(),
            trace: Vec::new(),
            unmapped_accesses: Vec::new(),

            clk_idx: idx(n, "sys_clock_i"),
            rst_idx: idx(n, "sys_reset_i"),
            eth_irq_idx: idx(n, "eth_irq_i"),
            ack_idx: idx(n, "wbm_ack_i"),
            data_i_idx: idx(n, "wbm_data_i"),
            cycle_o_idx: idx(n, "wbm_cycle_o"),
            strobe_o_idx: idx(n, "wbm_strobe_o"),
            we_o_idx: idx(n, "wbm_we_o"),
            addr_o_idx: idx(n, "wbm_addr_o"),
            data_o_idx: idx(n, "wbm_data_o"),
            sel_o_idx: idx(n, "wbm_sel_o"),

            pending_response: None,
            deferred_request: None,
            protected_dram_limit: 0,
            reset_cycles_remaining: 4,
            cycle_count: 0,
        }
    }

    pub fn is_sparc64_ir(name_to_idx: &HashMap<String, usize>) -> bool {
        const REQUIRED: &[&str] = &[
            "sys_clock_i",
            "sys_reset_i",
            "eth_irq_i",
            "wbm_ack_i",
            "wbm_data_i",
            "wbm_cycle_o",
            "wbm_strobe_o",
            "wbm_we_o",
            "wbm_addr_o",
            "wbm_data_o",
            "wbm_sel_o",
        ];
        REQUIRED.iter().all(|name| name_to_idx.contains_key(*name))
    }

    pub fn reset_core(&mut self, core: &mut CoreSimulator) {
        self.pending_response = None;
        self.deferred_request = None;
        self.trace.clear();
        self.unmapped_accesses.clear();
        self.reset_cycles_remaining = 4;
        self.cycle_count = 0;

        self.apply_inputs(core, true, None);
        core.evaluate();
    }

    pub fn load_rom(&mut self, data: &[u8], offset: usize) -> usize {
        if data.is_empty() {
            return 0;
        }
        let base = canonical_bus_addr(offset as u64);
        if !self.is_flash_addr(base) {
            return 0;
        }
        for (index, byte) in data.iter().enumerate() {
            self.flash.insert(flash_address(base + index as u64), *byte);
        }
        data.len()
    }

    pub fn load_memory(&mut self, data: &[u8], offset: usize) -> usize {
        if data.is_empty() {
            return 0;
        }
        let base = canonical_bus_addr(offset as u64);
        for (index, value) in data.iter().enumerate() {
            self.write_dram_byte(base + index as u64, *value);
        }
        if base == 0 {
            self.protected_dram_limit = self.protected_dram_limit.max(data.len() as u64);
        }
        data.len()
    }

    pub fn read_memory(&self, start: usize, out: &mut [u8], mapped: bool) -> usize {
        if out.is_empty() {
            return 0;
        }

        let base = canonical_bus_addr(start as u64);
        for (index, slot) in out.iter_mut().enumerate() {
            let addr = base + index as u64;
            *slot = if mapped {
                self.read_mapped_byte(addr).unwrap_or(0)
            } else {
                self.read_dram_byte(addr)
            };
        }
        out.len()
    }

    pub fn write_memory(&mut self, start: usize, data: &[u8], mapped: bool) -> usize {
        if data.is_empty() {
            return 0;
        }

        let base = canonical_bus_addr(start as u64);
        if mapped {
            for (index, value) in data.iter().enumerate() {
                let addr = base + index as u64;
                if self.is_flash_addr(addr) {
                    return index;
                }
                self.write_dram_byte(addr, *value);
            }
            return data.len();
        }

        for (index, value) in data.iter().enumerate() {
            self.write_dram_byte(base + index as u64, *value);
        }
        data.len()
    }

    pub fn read_rom(&self, start: usize, out: &mut [u8]) -> usize {
        if out.is_empty() {
            return 0;
        }

        let base = canonical_bus_addr(start as u64);
        for (index, slot) in out.iter_mut().enumerate() {
            *slot = self.read_flash_byte(base + index as u64);
        }
        out.len()
    }

    pub fn run_cycles(&mut self, core: &mut CoreSimulator, n: usize, until_mailbox: bool) -> usize {
        for elapsed in 1..=n {
            let reset_active = self.reset_cycles_remaining > 0;
            let acked_response = if reset_active {
                None
            } else {
                self.pending_response
            };

            self.apply_inputs(core, reset_active, acked_response);
            core.tick_forced();

            if let Some(response) = acked_response {
                self.record_acknowledged_response(response);
            }

            let current_request = if reset_active {
                None
            } else {
                self.sample_request(core)
            };
            let same_as_acked = |request: &Sparc64WishboneRequest| {
                acked_response
                    .map(|response| response.request == *request)
                    .unwrap_or(false)
            };
            let next_response = if reset_active {
                None
            } else if let Some(request) = current_request.filter(|request| !same_as_acked(request))
            {
                self.deferred_request = None;
                Some(self.service_request(request))
            } else if current_request.is_none() {
                self.deferred_request
                    .take()
                    .filter(|request| !same_as_acked(request))
                    .map(|request| self.service_request(request))
            } else {
                self.deferred_request = None;
                None
            };

            self.set_signal(core, self.clk_idx, 1);
            core.tick_forced();

            self.deferred_request = if next_response.is_none() && !reset_active {
                // A legitimately new transaction can first become visible only
                // after the rising edge updates IFU/LSU state. Filtering it
                // solely because it matches the just-acked request drops
                // repeated identical fetches, which stalls real SPARC64 code.
                self.sample_request(core)
            } else {
                None
            };

            self.pending_response = next_response;
            self.cycle_count = self.cycle_count.wrapping_add(1);
            self.reset_cycles_remaining = self.reset_cycles_remaining.saturating_sub(1);
            if until_mailbox {
                let wrote_status = acked_response.is_some_and(|ack| {
                    ack.request.write && ack.request.addr & !7 == MAILBOX_STATUS
                });
                if !self.unmapped_accesses.is_empty()
                    || (wrote_status && self.read_wishbone_word(MAILBOX_STATUS, 0xff).0 != 0)
                {
                    return elapsed;
                }
            }
        }
        n
    }

    pub fn trace_json(&self) -> String {
        serde_json::to_string(&self.trace).unwrap_or_else(|_| "[]".to_string())
    }

    pub fn unmapped_accesses_json(&self) -> String {
        serde_json::to_string(&self.unmapped_accesses).unwrap_or_else(|_| "[]".to_string())
    }

    fn apply_inputs(
        &mut self,
        core: &mut CoreSimulator,
        reset_active: bool,
        response: Option<PendingResponse>,
    ) {
        self.set_signal(core, self.clk_idx, 0);
        self.set_signal(core, self.rst_idx, if reset_active { 1 } else { 0 });
        self.set_signal(core, self.eth_irq_idx, 0);

        if let Some(response) = response {
            self.set_signal(core, self.ack_idx, 1);
            self.set_signal(core, self.data_i_idx, response.read_data as u128);
        } else {
            self.set_signal(core, self.ack_idx, 0);
            self.set_signal(core, self.data_i_idx, 0);
        }
    }

    fn sample_request(&self, core: &CoreSimulator) -> Option<Sparc64WishboneRequest> {
        if self.signal(core, self.cycle_o_idx) == 0 || self.signal(core, self.strobe_o_idx) == 0 {
            return None;
        }

        Some(Sparc64WishboneRequest {
            write: self.signal(core, self.we_o_idx) != 0,
            addr: canonical_bus_addr(self.signal(core, self.addr_o_idx) as u64),
            data: self.signal(core, self.data_o_idx) as u64,
            sel: (self.signal(core, self.sel_o_idx) & 0xFF) as u8,
        })
    }

    fn service_request(&mut self, request: Sparc64WishboneRequest) -> PendingResponse {
        if request.write {
            // A pending write has no side effects until ACK.
            PendingResponse {
                request,
                read_data: 0,
                unmapped: false,
            }
        } else {
            let (read_data, mapped) = self.read_wishbone_word(request.addr, request.sel);
            PendingResponse {
                request,
                read_data,
                unmapped: !mapped,
            }
        }
    }

    fn record_acknowledged_response(&mut self, response: PendingResponse) {
        let request = response.request;
        if response.unmapped
            || (request.write && !self.write_wishbone_word(request.addr, request.data, request.sel))
        {
            self.unmapped_accesses.push(Sparc64Fault {
                cycle: self.cycle_count,
                op: if response.request.write {
                    "write"
                } else {
                    "read"
                },
                addr: response.request.addr,
                sel: response.request.sel,
            });
        }

        self.trace.push(Sparc64WishboneTraceEvent {
            cycle: self.cycle_count,
            op: if response.request.write {
                "write"
            } else {
                "read"
            },
            addr: response.request.addr,
            sel: response.request.sel,
            write_data: if response.request.write {
                Some(response.request.data)
            } else {
                None
            },
            read_data: if response.request.write {
                None
            } else {
                Some(response.read_data)
            },
        });
    }

    fn read_wishbone_word(&self, addr: u64, sel: u8) -> (u64, bool) {
        let mut value = 0u64;
        let mut selected = false;

        for lane in 0..8 {
            let byte_addr = addr.wrapping_add(lane as u64);
            let Some(byte) = self.read_mapped_byte(byte_addr) else {
                if lane_selected(sel, lane) {
                    return (0, false);
                }
                continue;
            };
            value |= (byte as u64) << ((7 - lane) * 8);
            selected |= lane_selected(sel, lane);
        }

        (value, selected)
    }

    fn write_wishbone_word(&mut self, addr: u64, data: u64, sel: u8) -> bool {
        let mut mapped = false;

        for lane in 0..8 {
            if !lane_selected(sel, lane) {
                continue;
            }

            let byte_addr = canonical_bus_addr(addr.wrapping_add(lane as u64));
            if self.is_flash_addr(byte_addr) {
                return false;
            }
            if byte_addr < self.protected_dram_limit {
                mapped = true;
                continue;
            }

            let byte = ((data >> ((7 - lane) * 8)) & 0xFF) as u8;
            self.write_dram_byte(byte_addr, byte);
            mapped = true;
        }

        mapped
    }

    fn read_mapped_byte(&self, addr: u64) -> Option<u8> {
        let physical = canonical_bus_addr(addr);
        if self.is_flash_addr(physical) {
            return Some(self.read_flash_byte(physical));
        }

        if self.is_dram_addr(physical) {
            return Some(self.read_dram_byte(physical));
        }

        None
    }

    fn read_dram_byte(&self, addr: u64) -> u8 {
        if let Some(index) = self.fast_dram_index(addr) {
            self.memory.get(index).copied().unwrap_or(0)
        } else {
            *self.memory_sparse.get(&addr).unwrap_or(&0)
        }
    }

    fn write_dram_byte(&mut self, addr: u64, value: u8) {
        if let Some(index) = self.fast_dram_index(addr) {
            if self.memory.len() <= index {
                self.memory.resize(index + 1, 0);
            }
            self.memory[index] = value;
        } else {
            self.memory_sparse.insert(addr, value);
        }
    }

    fn read_flash_byte(&self, addr: u64) -> u8 {
        self.flash.get(&flash_address(addr)).copied().unwrap_or(0)
    }

    fn fast_dram_index(&self, addr: u64) -> Option<usize> {
        let physical = canonical_bus_addr(addr);
        if physical < FAST_DRAM_LIMIT as u64 {
            Some(physical as usize)
        } else {
            None
        }
    }

    fn is_flash_addr(&self, addr: u64) -> bool {
        canonical_bus_addr(addr) >= FLASH_BOOT_BASE
    }

    fn is_dram_addr(&self, addr: u64) -> bool {
        canonical_bus_addr(addr) < FLASH_BOOT_BASE
    }

    fn signal(&self, core: &CoreSimulator, idx: usize) -> u128 {
        core.signals.get(idx).copied().unwrap_or(0).into()
    }

    fn set_signal(&self, core: &mut CoreSimulator, idx: usize, value: u128) {
        if idx < core.signals.len() {
            core.signals[idx] = value as _;
        }
    }
}

fn idx(name_to_idx: &HashMap<String, usize>, name: &str) -> usize {
    *name_to_idx.get(name).unwrap_or(&0)
}

fn lane_selected(sel: u8, lane: usize) -> bool {
    (sel & (0x80 >> lane)) != 0
}

fn flash_address(addr: u64) -> u64 {
    let physical = canonical_bus_addr(addr);
    if (POWER_ON_PROM_BASE..POWER_ON_PROM_BASE + POWER_ON_PROM_SIZE).contains(&physical) {
        FLASH_BOOT_BASE + (physical - POWER_ON_PROM_BASE)
    } else {
        physical
    }
}

fn canonical_bus_addr(addr: u64) -> u64 {
    addr & PHYSICAL_ADDR_MASK
}

#[cfg(all(test, target_pointer_width = "64"))]
mod tests {
    use super::*;

    #[test]
    fn sparc64_power_on_prom_is_a_read_only_alias_of_the_boot_rom() {
        let core = CoreSimulator::new(
            r#"{"circt_json_version":1,"modules":[{"name":"boot","ports":[],"nets":[],
                "regs":[],"processes":[],"instances":[],"memories":[],"assigns":[]}]}"#,
        )
        .unwrap();
        let mut sim = Sparc64Extension::new(&core);
        let pc = 0xff_f000_0020;
        let tagged_pc = (1 << 63) | pc;
        let jump = 0x0d00_0040_81c1_a000_u64;
        let image = jump.to_be_bytes();
        assert_eq!(sim.load_rom(&image, (FLASH_BOOT_BASE + 0x20) as usize), 8);
        assert_eq!(sim.read_wishbone_word(tagged_pc, 0xf0), (jump, true));
        assert_eq!(sim.read_wishbone_word(pc, 0x0f), (jump, true));
        assert!(!sim.write_wishbone_word(pc, 0, 0xff));
        assert_eq!(sim.read_wishbone_word(pc, 0xff), (jump, true));
        assert_eq!(sim.read_wishbone_word(pc + 8, 0xff), (0, true));
        assert_eq!(sim.read_wishbone_word(pc, 0), (jump, false));
        let mut bytes = [0; 8];
        assert_eq!(sim.read_rom(pc as usize, &mut bytes), 8);
        assert_eq!(bytes, image);
        assert_eq!(sim.load_rom(&image, 0), 0);
        // Flash outside the W1 PROM window must remain independent and sparse.
        let other = pc + 0x80_0000;
        assert_eq!(sim.load_rom(&[0x55], other as usize), 1);
        assert_eq!(sim.read_wishbone_word(other, 0xff), (0x55 << 56, true));
        assert_eq!(sim.read_wishbone_word(pc, 0xff), (jump, true));
        assert_eq!(sim.flash.len(), 9);
    }
}
