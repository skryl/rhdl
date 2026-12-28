use crate::core::CoreSimulator;
use std::collections::HashMap;

pub use bus::*;

pub struct GameBoyExtension {
    pub rom: Vec<u8>,
    pub boot_rom: Vec<u8>,
    pub vram: Vec<u8>,
    pub wram: Vec<u8>,
    pub zpram: Vec<u8>,
    pub framebuffer: Vec<u8>,
    pub state: GbState,
    pub ppu_lcdc_on_idx: usize,
    pub ppu_h_div_cnt_idx: usize,
    pub ppu_h_cnt_idx: usize,
    pub ppu_v_cnt_idx: usize,
    pub ppu_vblank_irq_idx: usize,
    pub if_r_idx: usize,
    ports: GbPorts,
}

impl GbPorts {
    fn new(core: &CoreSimulator) -> Self {
        let find = |names: &[&str]| {
            names
                .iter()
                .find_map(|name| core.name_to_idx.get(*name).copied())
        };
        let input = |name: &str| {
            if core.input_names.iter().any(|port| port == name) {
                find(&[name])
            } else {
                None
            }
        };

        Self {
            clk: input("clk_sys"),
            reset: input("reset"),
            speedup: input("speedup"),
            ce: input("ce"),
            ce_n: input("ce_n"),
            ce_2x: input("ce_2x"),
            cart_rd: find(&["cart_rd"]),
            cart_wr: find(&["cart_wr"]),
            cart_di: find(&["cart_di"]),
            cart_do: input("cart_do"),
            addr: find(&["ext_bus_addr"]),
            a15: find(&["ext_bus_a15"]),
            boot_addr: find(&["boot_rom_addr", "boot_addr"]),
            boot_do: input("boot_rom_do"),
            cpu_do: find(&["gb_core__cpu_do", "cpu_do", "cart_di"]),
            vram_addr: find(&[
                "gb_core__vram_addr_cpu",
                "vram_addr_cpu",
                "vram0__address_a__bridge",
            ]),
            vram_we: find(&[
                "gb_core__vram_wren_cpu",
                "vram_wren_cpu",
                "vram0__wren_a__bridge",
            ]),
            zpram_addr: find(&[
                "gb_core__zpram_addr",
                "zpram_addr",
                "zpram__address_a__bridge",
            ]),
            zpram_we: find(&["gb_core__zpram_wren", "zpram_wren", "zpram__wren_a__bridge"]),
            wram_addr: find(&["gb_core__wram_addr", "wram_addr", "wram__address_a__bridge"]),
            wram_we: find(&["gb_core__wram_wren", "wram_wren", "wram__wren_a__bridge"]),
            // The handheld board owns this clock. Sampling it must never
            // make the runner drive it as an external divider input.
            lcd_ce: if core.output_names.iter().any(|name| name == "lcd_ce") {
                find(&["lcd_ce"])
            } else {
                None
            },
            lcd_enable: find(&["lcd_clkena"]),
            lcd_vsync: find(&["lcd_vsync"]),
            lcd_data: find(&["lcd_data_gb"]),
        }
    }
}

impl GameBoyExtension {
    pub fn is_gameboy_ir(signals: &HashMap<String, usize>) -> bool {
        signals.contains_key("clk_sys")
            && signals.contains_key("lcd_clkena")
            && signals.contains_key("lcd_data_gb")
            && (signals.contains_key("ce") || signals.contains_key("speedup"))
    }

    pub fn new(core: &CoreSimulator) -> Self {
        let find = |names: &[&str]| {
            names
                .iter()
                .find_map(|name| core.name_to_idx.get(*name).copied())
                .unwrap_or(usize::MAX)
        };
        Self {
            rom: vec![0; 2 * 1024 * 1024],
            boot_rom: vec![0; 256],
            vram: vec![0; 8192],
            wram: vec![0; 32768],
            zpram: vec![0; 127],
            framebuffer: vec![0; 160 * 144],
            state: GbState::default(),
            ppu_lcdc_on_idx: find(&["gb_core__video_unit__lcdc_on", "video_unit__lcdc_on"]),
            ppu_h_div_cnt_idx: find(&["gb_core__video_unit__h_div_cnt", "video_unit__h_div_cnt"]),
            ppu_h_cnt_idx: find(&["gb_core__video_unit__h_cnt", "video_unit__h_cnt"]),
            ppu_v_cnt_idx: find(&["gb_core__video_unit__v_cnt", "video_unit__v_cnt"]),
            ppu_vblank_irq_idx: find(&[
                "gb_core__vblank_irq",
                "vblank_irq",
                "gb_core__video_unit__vblank_irq",
                "video_unit__vblank_irq",
            ]),
            if_r_idx: find(&["gb_core__if_r", "if_r"]),
            ports: GbPorts::new(core),
        }
    }

    /// Read the currently selected MBC1 bank without changing mapper state.
    pub fn read_cartridge(&self, addr: usize) -> u8 {
        let mut state = self.state;
        state.cartridge(&self.rom, addr, false, 0, false)
    }

    /// Get framebuffer reference
    pub fn framebuffer(&self) -> &[u8] {
        &self.framebuffer
    }

    /// Get current frame count
    pub fn frame_count(&self) -> u64 {
        self.state.lcd.frame_count
    }

    /// Reset external state alongside the design while keeping both ROM images.
    pub fn reset(&mut self) {
        self.state = GbState::default();
        self.framebuffer.fill(0);
        self.vram.fill(0);
        self.wram.fill(0);
        self.zpram.fill(0);
    }

    /// Reset LCD state
    pub fn reset_lcd_state(&mut self) {
        self.state.lcd = GbLcdState::default();
        self.state.clock_phase = 0;
        self.framebuffer.fill(0);
    }
}
