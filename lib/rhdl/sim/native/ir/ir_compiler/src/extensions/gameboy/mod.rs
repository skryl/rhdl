//! Game Boy full system simulation extension
//!
//! Provides batched cycle execution with memory bridging for Game Boy (DMG)

use std::collections::HashMap;
use crate::core::CoreSimulator;

const INVALID_SIGNAL_IDX: usize = usize::MAX;

/// Result from running Game Boy cycles
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct GbCycleResult {
    pub cycles_run: usize,
    pub frames_completed: u32,
}

/// LCD state for Game Boy simulation
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct GbLcdState {
    pub x: u32,
    pub y: u32,
    pub prev_clkena: u32,
    pub prev_vsync: u32,
    pub frame_count: u64,
}

/// Game Boy specific extension state
pub struct GameBoyExtension {
    /// Game Boy ROM (up to 1MB)
    pub rom: Vec<u8>,
    /// Game Boy VRAM (8KB)
    pub vram: Vec<u8>,
    /// Game Boy WRAM (32KB for GBC, 8KB for DMG)
    pub wram: Vec<u8>,
    /// Game Boy boot ROM (256 bytes for DMG)
    pub boot_rom: Vec<u8>,
    /// Game Boy ZPRAM/HRAM (127 bytes, $FF80-$FFFE)
    pub zpram: Vec<u8>,
    /// Framebuffer (160x144 pixels, 2-bit grayscale stored as u8)
    pub framebuffer: Vec<u8>,

    // Signal indices
    pub clk_sys_idx: usize,
    pub ce_idx: usize,
    pub speed_ctrl_ce_idx: usize,
    pub gb_core_ce_idx: usize,
    pub video_unit_ce_idx: usize,
    pub cpu_clken_idx: usize,
    pub sm83_clken_idx: usize,

    // LCD signals
    pub lcd_clkena_idx: usize,
    pub lcd_data_gb_idx: usize,
    pub lcd_hsync_idx: usize,
    pub lcd_vsync_idx: usize,
    pub lcd_on_idx: usize,

    // PPU signals
    pub ppu_mode3_idx: usize,
    pub ppu_lcdc_on_idx: usize,
    pub ppu_h_div_cnt_idx: usize,
    pub ppu_pcnt_idx: usize,
    pub ppu_h_cnt_idx: usize,
    pub ppu_v_cnt_idx: usize,
    pub ppu_vblank_irq_idx: usize,

    // Interrupt signals
    pub if_r_idx: usize,

    // Cart/ROM signals
    pub cart_rd_idx: usize,
    pub cart_do_idx: usize,
    pub ext_bus_addr_idx: usize,
    pub ext_bus_a15_idx: usize,

    // VRAM signals
    pub vram_addr_cpu_idx: usize,
    pub vram_wren_cpu_idx: usize,
    pub cpu_do_idx: usize,
    pub vram0_q_a_idx: usize,
    pub vram0_q_b_idx: usize,
    pub vram_addr_ppu_idx: usize,
    pub vram_do_idx: usize,
    pub vram_data_ppu_idx: usize,
    pub video_unit_vram_data_idx: usize,

    // Boot ROM signals
    pub sel_boot_rom_idx: usize,
    pub boot_rom_addr_idx: usize,
    pub boot_do_idx: usize,

    // ZPRAM signals
    pub zpram_addr_idx: usize,
    pub zpram_wren_idx: usize,
    pub zpram_do_idx: usize,
    pub zpram_q_a_idx: usize,

    // WRAM signals
    pub wram_addr_idx: usize,
    pub wram_wren_idx: usize,
    pub wram_do_idx: usize,
    pub wram_q_a_idx: usize,

    // LCD state
    pub lcd_state: GbLcdState,
}

impl GameBoyExtension {
    /// Create Game Boy extension by detecting signal indices from the simulator
    pub fn new(core: &CoreSimulator) -> Self {
        let n = &core.name_to_idx;

        // Helper to find signal with optional prefixes
        let find = |names: &[&str]| -> usize {
            for name in names {
                if let Some(&idx) = n.get(*name) {
                    return idx;
                }
            }
            INVALID_SIGNAL_IDX
        };

        Self {
            rom: vec![0u8; 1024 * 1024],  // 1MB for Game Boy ROMs
            vram: vec![0u8; 8192],         // 8KB VRAM
            wram: vec![0u8; 32768],        // 32KB WRAM (8KB for DMG, up to 32KB for GBC)
            boot_rom: vec![0u8; 256],      // 256 bytes for DMG boot ROM
            zpram: vec![0u8; 127],         // 127 bytes for HRAM ($FF80-$FFFE)
            framebuffer: vec![0u8; 160 * 144],

            clk_sys_idx: find(&["clk_sys", "gb_core__clk_sys"]),
            ce_idx: find(&["ce", "gb_core__ce"]),
            speed_ctrl_ce_idx: find(&["speed_ctrl__ce"]),
            gb_core_ce_idx: find(&["gb_core__ce"]),
            video_unit_ce_idx: find(&["gb_core__video_unit__ce"]),
            cpu_clken_idx: find(&["gb_core__cpu_clken", "cpu_clken"]),
            sm83_clken_idx: find(&["gb_core__cpu__clken", "cpu__clken"]),

            lcd_clkena_idx: find(&["lcd_clkena"]),
            lcd_data_gb_idx: find(&["lcd_data_gb"]),
            lcd_hsync_idx: find(&["lcd_hsync"]),
            lcd_vsync_idx: find(&["lcd_vsync"]),
            lcd_on_idx: find(&["lcd_on"]),

            ppu_mode3_idx: find(&["gb_core__video_unit__mode3", "video_unit__mode3"]),
            ppu_lcdc_on_idx: find(&["gb_core__video_unit__lcdc_on", "video_unit__lcdc_on"]),
            ppu_h_div_cnt_idx: find(&["gb_core__video_unit__h_div_cnt", "video_unit__h_div_cnt"]),
            ppu_pcnt_idx: find(&["gb_core__video_unit__pcnt", "video_unit__pcnt"]),
            ppu_h_cnt_idx: find(&["gb_core__video_unit__h_cnt", "video_unit__h_cnt"]),
            ppu_v_cnt_idx: find(&["gb_core__video_unit__v_cnt", "video_unit__v_cnt"]),
            ppu_vblank_irq_idx: find(&["gb_core__vblank_irq", "vblank_irq", "gb_core__video_unit__vblank_irq", "video_unit__vblank_irq"]),

            if_r_idx: find(&["gb_core__if_r", "if_r"]),

            cart_rd_idx: find(&["cart_rd"]),
            cart_do_idx: find(&["cart_do"]),
            ext_bus_addr_idx: find(&["ext_bus_addr"]),
            ext_bus_a15_idx: find(&["ext_bus_a15"]),

            vram_addr_cpu_idx: find(&[
                "gb_core__vram_addr_cpu",
                "vram_addr_cpu",
                "vram0__address_a__bridge",
            ]),
            vram_wren_cpu_idx: find(&[
                "gb_core__vram_wren_cpu",
                "vram_wren_cpu",
                "vram0__wren_a__bridge",
            ]),
            cpu_do_idx: find(&["gb_core__cpu_do", "cpu_do"]),
            vram0_q_a_idx: find(&[
                "gb_core__vram0__q_a",
                "gb_core__vram0__q_a_reg",
                "vram0__q_a",
                "vram0_q_a",
            ]),
            vram0_q_b_idx: find(&[
                "gb_core__vram0__q_b",
                "gb_core__vram0__q_b_reg",
                "vram0__q_b",
                "vram0_q_b",
            ]),
            vram_addr_ppu_idx: find(&[
                "gb_core__vram_addr_ppu",
                "vram_addr_ppu",
                "vram0__address_b__bridge",
            ]),
            vram_do_idx: find(&["gb_core__vram_do", "vram_do"]),
            vram_data_ppu_idx: find(&["gb_core__vram_data_ppu", "vram_data_ppu"]),
            video_unit_vram_data_idx: find(&["gb_core__video_unit__vram_data", "video_unit__vram_data"]),

            sel_boot_rom_idx: find(&[
                "gb_core__sel_boot_rom",
                "sel_boot_rom",
                "boot_rom__enable_a__bridge",
                "boot_rom__cs_a__bridge",
            ]),
            boot_rom_addr_idx: find(&[
                "gb_core__boot_rom_addr",
                "boot_rom_addr",
                "boot_addr",
                "boot_rom__address_a__bridge",
            ]),
            // IMPORTANT: Prefer the driven input port; only fall back to internal nets if needed.
            boot_do_idx: find(&["boot_rom_do", "gb_core__boot_rom_do", "boot_rom_q_a"]),

            zpram_addr_idx: find(&[
                "gb_core__zpram_addr",
                "zpram_addr",
                "zpram__address_a__bridge",
            ]),
            zpram_wren_idx: find(&[
                "gb_core__zpram_wren",
                "zpram_wren",
                "zpram__wren_a__bridge",
            ]),
            zpram_do_idx: find(&["gb_core__zpram_do", "zpram_do"]),
            zpram_q_a_idx: find(&["gb_core__zpram__q_a", "zpram__q_a", "zpram_q_a"]),

            wram_addr_idx: find(&[
                "gb_core__wram_addr",
                "wram_addr",
                "wram__address_a__bridge",
            ]),
            wram_wren_idx: find(&[
                "gb_core__wram_wren",
                "wram_wren",
                "wram__wren_a__bridge",
            ]),
            wram_do_idx: find(&["gb_core__wram_do", "wram_do"]),
            wram_q_a_idx: find(&["gb_core__wram__q_a", "wram__q_a", "wram_q_a"]),

            lcd_state: GbLcdState::default(),
        }
    }

    /// Check if the simulator has Game Boy specific signals
    pub fn is_gameboy_ir(name_to_idx: &HashMap<String, usize>) -> bool {
        name_to_idx.contains_key("lcd_clkena")
            && name_to_idx.contains_key("lcd_data_gb")
            && name_to_idx.contains_key("ce")
    }

    /// Load ROM data
    pub fn load_rom(&mut self, data: &[u8]) {
        let len = data.len().min(self.rom.len());
        self.rom[..len].copy_from_slice(&data[..len]);
    }

    /// Load boot ROM data
    pub fn load_boot_rom(&mut self, data: &[u8]) {
        let len = data.len().min(self.boot_rom.len());
        self.boot_rom[..len].copy_from_slice(&data[..len]);
    }

    /// Read from VRAM
    pub fn read_vram(&self, addr: usize) -> u8 {
        if addr < self.vram.len() {
            self.vram[addr]
        } else {
            0
        }
    }

    /// Write to VRAM
    pub fn write_vram(&mut self, addr: usize, data: u8) {
        if addr < self.vram.len() {
            self.vram[addr] = data;
        }
    }

    /// Read from ZPRAM
    pub fn read_zpram(&self, addr: usize) -> u8 {
        if addr < self.zpram.len() {
            self.zpram[addr]
        } else {
            0
        }
    }

    /// Write to ZPRAM
    pub fn write_zpram(&mut self, addr: usize, data: u8) {
        if addr < self.zpram.len() {
            self.zpram[addr] = data;
        }
    }

    /// Read from WRAM
    pub fn read_wram(&self, addr: usize) -> u8 {
        if addr < self.wram.len() {
            self.wram[addr]
        } else {
            0
        }
    }

    /// Write to WRAM
    pub fn write_wram(&mut self, addr: usize, data: u8) {
        if addr < self.wram.len() {
            self.wram[addr] = data;
        }
    }

    /// Get framebuffer reference
    pub fn framebuffer(&self) -> &[u8] {
        &self.framebuffer
    }

    /// Get current frame count
    pub fn frame_count(&self) -> u64 {
        self.lcd_state.frame_count
    }

    /// Reset LCD state
    pub fn reset_lcd_state(&mut self) {
        self.lcd_state = GbLcdState::default();
        self.framebuffer.fill(0);
    }

    /// Run batched Game Boy cycles
    pub fn run_gb_cycles(&mut self, core: &mut CoreSimulator, n: usize) -> GbCycleResult {
        if !core.compiled {
            return GbCycleResult::default();
        }

        #[cfg(feature = "aot")]
        unsafe {
            let result = crate::aot_generated::run_gb_cycles(
                core.signals.as_mut_ptr(),
                core.signals.len(),
                n,
                core.prev_clock_values.as_mut_ptr(),
                core.next_regs.as_mut_ptr(),
                self.framebuffer.as_mut_ptr(),
                (&mut self.lcd_state as *mut GbLcdState).cast::<crate::aot_generated::GbLcdState>(),
                self.rom.as_ptr(),
                self.rom.len(),
                self.vram.as_mut_ptr(),
                self.vram.len(),
                self.boot_rom.as_ptr(),
                self.boot_rom.len(),
                self.zpram.as_mut_ptr(),
                self.zpram.len(),
                self.wram.as_mut_ptr(),
                self.wram.len(),
            );
            GbCycleResult {
                cycles_run: result.cycles_run,
                frames_completed: result.frames_completed,
            }
        }

        #[cfg(not(feature = "aot"))]
        unsafe {
            let lib = core.compiled_lib.as_ref().unwrap();
            type RunGbCyclesFn = unsafe extern "C" fn(
                signals: *mut u128,
                signals_len: usize,
                n: usize,
                old_clocks: *mut u128,
                next_regs: *mut u128,
                framebuffer: *mut u8,
                lcd_state: *mut GbLcdState,
                rom: *const u8,
                rom_len: usize,
                vram: *mut u8,
                vram_len: usize,
                boot_rom: *const u8,
                boot_rom_len: usize,
                zpram: *mut u8,
                zpram_len: usize,
                wram: *mut u8,
                wram_len: usize,
            ) -> GbCycleResult;

            let func: libloading::Symbol<RunGbCyclesFn> = lib.get(b"run_gb_cycles")
                .expect("run_gb_cycles function not found - is this a Game Boy IR?");

            let result = func(
                core.signals.as_mut_ptr(),
                core.signals.len(),
                n,
                core.prev_clock_values.as_mut_ptr(),
                core.next_regs.as_mut_ptr(),
                self.framebuffer.as_mut_ptr(),
                &mut self.lcd_state,
                self.rom.as_ptr(),
                self.rom.len(),
                self.vram.as_mut_ptr(),
                self.vram.len(),
                self.boot_rom.as_ptr(),
                self.boot_rom.len(),
                self.zpram.as_mut_ptr(),
                self.zpram.len(),
                self.wram.as_mut_ptr(),
                self.wram.len(),
            );

            result
        }
    }

    /// Generate Game Boy specific batched execution code
    pub fn generate_code(core: &CoreSimulator) -> String {
        let mut code = String::new();
        let n = &core.name_to_idx;

        // Helper to find signal with optional prefixes
        let find = |names: &[&str]| -> usize {
            for name in names {
                if let Some(&idx) = n.get(*name) {
                    return idx;
                }
            }
            INVALID_SIGNAL_IDX
        };

        // Get signal indices
        let clk_sys_idx = find(&["clk_sys", "gb_core__clk_sys"]);
        let ce_idx = find(&["ce", "gb_core__ce"]);
        let speed_ctrl_ce_idx = find(&["speed_ctrl__ce"]);
        let speed_ctrl_clkdiv_idx = find(&["speed_ctrl__clkdiv"]);
        let gb_core_ce_idx = find(&["gb_core__ce"]);
        let video_unit_ce_idx = find(&["gb_core__video_unit__ce"]);
        let cpu_clken_idx = find(&["gb_core__cpu_clken", "cpu_clken"]);
        let sm83_clken_idx = find(&["gb_core__cpu__clken", "cpu__clken"]);

        let lcd_clkena_idx = find(&["lcd_clkena"]);
        let lcd_data_gb_idx = find(&["lcd_data_gb"]);
        let lcd_vsync_idx = find(&["lcd_vsync"]);

        let cart_rd_idx = find(&["cart_rd"]);
        let cart_do_idx = find(&["cart_do"]);
        let ext_bus_addr_idx = find(&["ext_bus_addr"]);
        let ext_bus_a15_idx = find(&["ext_bus_a15"]);

        let vram_addr_cpu_idx = find(&[
            "gb_core__vram_addr_cpu",
            "vram_addr_cpu",
            "vram0__address_a__bridge",
        ]);
        let vram_wren_cpu_idx = find(&[
            "gb_core__vram_wren_cpu",
            "vram_wren_cpu",
            "vram0__wren_a__bridge",
        ]);
        let cpu_do_idx = find(&["gb_core__cpu_do", "cpu_do"]);
        let vram0_q_a_idx = find(&[
            "gb_core__vram0__q_a",
            "gb_core__vram0__q_a_reg",
            "vram0__q_a",
            "vram0_q_a",
        ]);
        let vram0_q_b_idx = find(&[
            "gb_core__vram0__q_b",
            "gb_core__vram0__q_b_reg",
            "vram0__q_b",
            "vram0_q_b",
        ]);
        let vram_addr_ppu_idx = find(&[
            "gb_core__vram_addr_ppu",
            "vram_addr_ppu",
            "vram0__address_b__bridge",
        ]);
        let video_unit_vram_data_idx = find(&["gb_core__video_unit__vram_data", "video_unit__vram_data"]);

        let sel_boot_rom_idx = find(&[
            "gb_core__sel_boot_rom",
            "sel_boot_rom",
            "boot_rom__enable_a__bridge",
            "boot_rom__cs_a__bridge",
        ]);
        let boot_rom_addr_idx = find(&[
            "gb_core__boot_rom_addr",
            "boot_rom_addr",
            "boot_addr",
            "boot_rom__address_a__bridge",
        ]);
        // IMPORTANT: Prefer the driven input port; only fall back to internal nets if needed.
        let boot_do_idx = find(&["boot_rom_do", "gb_core__boot_rom_do", "boot_rom_q_a"]);

        let zpram_addr_idx = find(&[
            "gb_core__zpram_addr",
            "zpram_addr",
            "zpram__address_a__bridge",
        ]);
        let zpram_wren_idx = find(&[
            "gb_core__zpram_wren",
            "zpram_wren",
            "zpram__wren_a__bridge",
        ]);
        let zpram_q_a_idx = find(&["gb_core__zpram__q_a", "zpram__q_a", "zpram_q_a"]);

        let wram_addr_idx = find(&[
            "gb_core__wram_addr",
            "wram_addr",
            "wram__address_a__bridge",
        ]);
        let wram_wren_idx = find(&[
            "gb_core__wram_wren",
            "wram_wren",
            "wram__wren_a__bridge",
        ]);
        let wram_q_a_idx = find(&["gb_core__wram__q_a", "wram__q_a", "wram_q_a"]);

        let clock_indices: Vec<usize> = core.clock_indices.clone();
        let num_clocks = clock_indices.len().max(1);
        let num_regs = core.seq_targets.len();

        code.push_str("\n// ============================================================================\n");
        code.push_str("// Game Boy Extension: Batched Cycle Execution with LCD Capture\n");
        code.push_str("// ============================================================================\n\n");

        // GbLcdState struct
        code.push_str("#[repr(C)]\n");
        code.push_str("#[derive(Clone, Copy, Default)]\n");
        code.push_str("pub struct GbLcdState {\n");
        code.push_str("    pub x: u32,\n");
        code.push_str("    pub y: u32,\n");
        code.push_str("    pub prev_clkena: u32,\n");
        code.push_str("    pub prev_vsync: u32,\n");
        code.push_str("    pub frame_count: u64,\n");
        code.push_str("}\n\n");

        // GbCycleResult struct
        code.push_str("#[repr(C)]\n");
        code.push_str("#[derive(Clone, Copy, Default)]\n");
        code.push_str("pub struct GbCycleResult {\n");
        code.push_str("    pub cycles_run: usize,\n");
        code.push_str("    pub frames_completed: u32,\n");
        code.push_str("}\n\n");

        // run_gb_cycles function
        code.push_str("#[no_mangle]\n");
        code.push_str("pub unsafe extern \"C\" fn run_gb_cycles(\n");
        code.push_str("    signals: *mut u128,\n");
        code.push_str("    signals_len: usize,\n");
        code.push_str("    n: usize,\n");
        code.push_str("    _old_clocks: *mut u128,\n");
        code.push_str("    _next_regs: *mut u128,\n");
        code.push_str("    framebuffer: *mut u8,\n");
        code.push_str("    lcd_state: *mut GbLcdState,\n");
        code.push_str("    rom: *const u8,\n");
        code.push_str("    rom_len: usize,\n");
        code.push_str("    vram: *mut u8,\n");
        code.push_str("    vram_len: usize,\n");
        code.push_str("    boot_rom: *const u8,\n");
        code.push_str("    boot_rom_len: usize,\n");
        code.push_str("    zpram: *mut u8,\n");
        code.push_str("    zpram_len: usize,\n");
        code.push_str("    wram: *mut u8,\n");
        code.push_str("    wram_len: usize,\n");
        code.push_str(") -> GbCycleResult {\n");
        code.push_str("    let signals = std::slice::from_raw_parts_mut(signals, signals_len);\n");
        code.push_str(&format!("    let mut old_clocks = [0u128; {}];\n", num_clocks));
        code.push_str(&format!("    let mut next_regs = [0u128; {}];\n", num_regs.max(1)));
        code.push_str("    let framebuffer = std::slice::from_raw_parts_mut(framebuffer, 160 * 144);\n");
        code.push_str("    let lcd = &mut *lcd_state;\n");
        code.push_str("    let rom = std::slice::from_raw_parts(rom, rom_len);\n");
        code.push_str("    let vram = std::slice::from_raw_parts_mut(vram, vram_len);\n");
        code.push_str("    let boot_rom = std::slice::from_raw_parts(boot_rom, boot_rom_len);\n");
        code.push_str("    let zpram = std::slice::from_raw_parts_mut(zpram, zpram_len);\n");
        code.push_str("    let wram = std::slice::from_raw_parts_mut(wram, wram_len);\n");
        code.push_str("    let mut frames_completed: u32 = 0;\n\n");

        // Initialize old_clocks from current signal values
        for (i, &clk) in clock_indices.iter().enumerate() {
            code.push_str(&format!("    old_clocks[{}] = signals[{}];\n", i, clk));
        }
        code.push_str("\n");

        code.push_str("    for _ in 0..n {\n");

        // Each batched DMG cycle represents one CPU clock. Start the wrapper
        // at phase zero because tick recomputes CE from the divider.
        if speed_ctrl_clkdiv_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 0; // speed_ctrl__clkdiv\n", speed_ctrl_clkdiv_idx));
        }

        // Force CE and cpu_clken high for DMG mode
        if ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // ce\n", ce_idx));
        }
        if speed_ctrl_ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // speed_ctrl__ce\n", speed_ctrl_ce_idx));
        }
        if gb_core_ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // gb_core__ce\n", gb_core_ce_idx));
        }
        if video_unit_ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // video_unit__ce\n", video_unit_ce_idx));
        }
        if cpu_clken_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // cpu_clken\n", cpu_clken_idx));
        }
        if sm83_clken_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // sm83_clken\n", sm83_clken_idx));
        }
        code.push_str("\n");

        // Clock falling edge
        if clk_sys_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 0; // clk_sys low\n", clk_sys_idx));
        }
        code.push_str("        evaluate_inline(signals, std::ptr::null(), std::ptr::null());\n\n");

        // Force CE signals AFTER evaluate to override speed_ctrl clock divider
        // (speed_ctrl__ce is computed based on a counter, but we want ce=1 every cycle)
        if ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // ce (force after eval)\n", ce_idx));
        }
        if speed_ctrl_ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // speed_ctrl__ce (force after eval)\n", speed_ctrl_ce_idx));
        }
        if gb_core_ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // gb_core__ce (force after eval)\n", gb_core_ce_idx));
        }
        if video_unit_ce_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // video_unit__ce (force after eval)\n", video_unit_ce_idx));
        }
        if cpu_clken_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // cpu_clken (force after eval)\n", cpu_clken_idx));
        }
        if sm83_clken_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // sm83_clken (force after eval)\n", sm83_clken_idx));
        }
        code.push_str("\n");

        // ROM read handling
        if cart_rd_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let cart_rd = signals[{}];\n", cart_rd_idx));
        } else {
            code.push_str("        let cart_rd = 0u128;\n");
        }
        if ext_bus_addr_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let ext_addr = signals[{}] as usize;\n", ext_bus_addr_idx));
        } else {
            code.push_str("        let ext_addr = 0usize;\n");
        }
        if ext_bus_a15_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let a15 = signals[{}];\n", ext_bus_a15_idx));
        } else {
            code.push_str("        let a15 = 0u128;\n");
        }
        code.push_str("        if cart_rd != 0 {\n");
        code.push_str("            let full_addr = ext_addr | ((a15 as usize) << 15);\n");
        code.push_str("            if full_addr < rom_len {\n");
        if cart_do_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("                signals[{}] = rom[full_addr] as u128;\n", cart_do_idx));
        }
        code.push_str("            }\n");
        code.push_str("        }\n\n");

        // Boot ROM handling
        if sel_boot_rom_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let sel_boot_rom = signals[{}];\n", sel_boot_rom_idx));
        } else {
            code.push_str("        let sel_boot_rom = 0u128;\n");
        }
        code.push_str("        if sel_boot_rom != 0 {\n");
        if boot_rom_addr_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            let boot_addr = (signals[{}] as usize) & 0xFF;\n", boot_rom_addr_idx));
        } else {
            code.push_str("            let boot_addr = 0usize;\n");
        }
        code.push_str("            if boot_addr < boot_rom_len {\n");
        if boot_do_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("                signals[{}] = boot_rom[boot_addr] as u128;\n", boot_do_idx));
        }
        code.push_str("            }\n");
        code.push_str("        }\n\n");

        // VRAM CPU read (inject into DPRAM output)
        if vram_addr_cpu_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let vram_addr_cpu = (signals[{}] as usize) & 0x1FFF;\n", vram_addr_cpu_idx));
        } else {
            code.push_str("        let vram_addr_cpu = 0usize;\n");
        }
        code.push_str("        if vram_addr_cpu < vram_len {\n");
        if vram0_q_a_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            signals[{}] = vram[vram_addr_cpu] as u128;\n", vram0_q_a_idx));
        }
        code.push_str("        }\n\n");

        // VRAM PPU read
        if vram_addr_ppu_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let vram_addr_ppu = (signals[{}] as usize) & 0x1FFF;\n", vram_addr_ppu_idx));
        } else {
            code.push_str("        let vram_addr_ppu = 0usize;\n");
        }
        code.push_str("        if vram_addr_ppu < vram_len {\n");
        if vram0_q_b_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            signals[{}] = vram[vram_addr_ppu] as u128;\n", vram0_q_b_idx));
        }
        if video_unit_vram_data_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            signals[{}] = vram[vram_addr_ppu] as u128;\n", video_unit_vram_data_idx));
        }
        code.push_str("        }\n\n");

        // ZPRAM read
        if zpram_addr_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let zpram_addr = (signals[{}] as usize) & 0x7F;\n", zpram_addr_idx));
        } else {
            code.push_str("        let zpram_addr = 0usize;\n");
        }
        code.push_str("        if zpram_addr < zpram_len {\n");
        if zpram_q_a_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            signals[{}] = zpram[zpram_addr] as u128;\n", zpram_q_a_idx));
        }
        code.push_str("        }\n\n");

        // WRAM read (inject into DPRAM output)
        if wram_addr_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let wram_addr = (signals[{}] as usize) & 0x7FFF;\n", wram_addr_idx));
        } else {
            code.push_str("        let wram_addr = 0usize;\n");
        }
        code.push_str("        if wram_addr < wram_len {\n");
        if wram_q_a_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            signals[{}] = wram[wram_addr] as u128;\n", wram_q_a_idx));
        }
        code.push_str("        }\n\n");

        // Sample writes and LCD outputs while the clock enable is still high.
        // VRAM write
        if vram_wren_cpu_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let vram_wren = signals[{}];\n", vram_wren_cpu_idx));
        } else {
            code.push_str("        let vram_wren = 0u128;\n");
        }
        code.push_str("        if vram_wren != 0 {\n");
        if vram_addr_cpu_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            let addr = (signals[{}] as usize) & 0x1FFF;\n", vram_addr_cpu_idx));
        } else {
            code.push_str("            let addr = 0usize;\n");
        }
        code.push_str("            if addr < vram_len {\n");
        if cpu_do_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("                vram[addr] = (signals[{}] & 0xFF) as u8;\n", cpu_do_idx));
        }
        code.push_str("            }\n");
        code.push_str("        }\n\n");

        // ZPRAM write
        if zpram_wren_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let zpram_wren = signals[{}];\n", zpram_wren_idx));
        } else {
            code.push_str("        let zpram_wren = 0u128;\n");
        }
        code.push_str("        if zpram_wren != 0 {\n");
        if zpram_addr_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            let addr = (signals[{}] as usize) & 0x7F;\n", zpram_addr_idx));
        } else {
            code.push_str("            let addr = 0usize;\n");
        }
        code.push_str("            if addr < zpram_len {\n");
        if cpu_do_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("                zpram[addr] = (signals[{}] & 0xFF) as u8;\n", cpu_do_idx));
        }
        code.push_str("            }\n");
        code.push_str("        }\n\n");

        // WRAM write
        if wram_wren_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let wram_wren = signals[{}];\n", wram_wren_idx));
        } else {
            code.push_str("        let wram_wren = 0u128;\n");
        }
        code.push_str("        if wram_wren != 0 {\n");
        if wram_addr_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("            let addr = (signals[{}] as usize) & 0x7FFF;\n", wram_addr_idx));
        } else {
            code.push_str("            let addr = 0usize;\n");
        }
        code.push_str("            if addr < wram_len {\n");
        if cpu_do_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("                wram[addr] = (signals[{}] & 0xFF) as u8;\n", cpu_do_idx));
        }
        code.push_str("            }\n");
        code.push_str("        }\n\n");

        // LCD capture
        if lcd_clkena_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let lcd_clkena = signals[{}];\n", lcd_clkena_idx));
        } else {
            code.push_str("        let lcd_clkena = 0u128;\n");
        }
        if lcd_vsync_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let lcd_vsync = signals[{}];\n", lcd_vsync_idx));
        } else {
            code.push_str("        let lcd_vsync = 0u128;\n");
        }
        if lcd_data_gb_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        let lcd_data = (signals[{}] & 0x3) as u8;\n", lcd_data_gb_idx));
        } else {
            code.push_str("        let lcd_data = 0u8;\n");
        }
        code.push_str("\n");
        code.push_str("        // Rising edge of lcd_clkena: capture pixel\n");
        code.push_str("        if lcd_clkena != 0 && lcd.prev_clkena == 0 {\n");
        code.push_str("            if lcd.x < 160 && lcd.y < 144 {\n");
        code.push_str("                let idx = (lcd.y as usize) * 160 + (lcd.x as usize);\n");
        code.push_str("                framebuffer[idx] = lcd_data;\n");
        code.push_str("            }\n");
        code.push_str("            lcd.x += 1;\n");
        code.push_str("            if lcd.x >= 160 {\n");
        code.push_str("                lcd.x = 0;\n");
        code.push_str("                lcd.y += 1;\n");
        code.push_str("            }\n");
        code.push_str("        }\n\n");

        code.push_str("        // Rising edge of lcd_vsync: end of frame\n");
        code.push_str("        if lcd_vsync != 0 && lcd.prev_vsync == 0 {\n");
        code.push_str("            lcd.x = 0;\n");
        code.push_str("            lcd.y = 0;\n");
        code.push_str("            lcd.frame_count += 1;\n");
        code.push_str("            frames_completed += 1;\n");
        code.push_str("        }\n\n");

        code.push_str("        lcd.prev_clkena = lcd_clkena as u32;\n");
        code.push_str("        lcd.prev_vsync = lcd_vsync as u32;\n");

        // Clock rising edge
        for (i, &clk) in clock_indices.iter().enumerate() {
            code.push_str(&format!("        old_clocks[{}] = signals[{}];\n", i, clk));
        }
        if clk_sys_idx != INVALID_SIGNAL_IDX {
            code.push_str(&format!("        signals[{}] = 1; // clk_sys high\n", clk_sys_idx));
        }
        code.push_str("        tick_inline(signals, &mut old_clocks, &mut next_regs);\n\n");
        code.push_str("    }\n\n");

        code.push_str("    GbCycleResult {\n");
        code.push_str("        cycles_run: n,\n");
        code.push_str("        frames_completed,\n");
        code.push_str("    }\n");
        code.push_str("}\n");

        code
    }
}
