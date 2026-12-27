// This file also compiles inside an AOT/dynamic simulator. Only input ports
// are writable. All internal wires, memories and registers belong to the
// circuit, including the clock divider and dual port RAMs.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct GbCycleResult {
    pub cycles_run: usize,
    pub frames_completed: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct GbLcdState {
    pub x: u32,
    pub y: u32,
    pub prev_clkena: u32,
    pub prev_vsync: u32,
    pub frame_count: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct GbState {
    pub lcd: GbLcdState,
    pub(super) bank_low: u8,
    pub(super) bank_high: u8,
    pub(super) banking_mode: u8,
    pub(super) clock_phase: u8,
}

impl GbState {
    #[inline]
    pub(super) fn cartridge(
        &mut self,
        rom: &[u8],
        addr: usize,
        write: bool,
        data: u8,
        reset: bool,
    ) -> u8 {
        let mbc1 = matches!(rom.get(0x147), Some(1..=3));
        let index = if mbc1 {
            if reset {
                self.bank_low = 1;
                self.bank_high = 0;
                self.banking_mode = 0;
            } else if write {
                match addr {
                    0x2000..=0x3fff => self.bank_low = (data & 31).max(1),
                    0x4000..=0x5fff => self.bank_high = data & 3,
                    0x6000..=0x7fff => self.banking_mode = data & 1,
                    _ => {}
                }
            }

            let upper = (self.bank_high as usize) << 5;
            let bank = match addr {
                0..=0x3fff if self.banking_mode == 0 => 0,
                0..=0x3fff => upper,
                0x4000..=0x7fff => upper | self.bank_low.max(1) as usize,
                _ => return 0xff,
            };
            let banks = match rom.get(0x148).copied() {
                Some(size @ 0..=8) => 2usize << size,
                Some(0x52) => 72,
                Some(0x53) => 80,
                Some(0x54) => 96,
                _ => 2,
            };
            (bank % banks) * 0x4000 + (addr & 0x3fff)
        } else {
            addr
        };
        rom.get(index).copied().unwrap_or(0xff)
    }
}

#[derive(Debug, Clone, Copy)]
pub struct GbPorts {
    pub clk: Option<usize>,
    pub reset: Option<usize>,
    pub speedup: Option<usize>,
    pub ce: Option<usize>,
    pub ce_n: Option<usize>,
    pub ce_2x: Option<usize>,
    pub cart_rd: Option<usize>,
    pub cart_wr: Option<usize>,
    pub cart_di: Option<usize>,
    pub cart_do: Option<usize>,
    pub addr: Option<usize>,
    pub a15: Option<usize>,
    pub boot_addr: Option<usize>,
    pub boot_do: Option<usize>,
    pub cpu_do: Option<usize>,
    pub vram_addr: Option<usize>,
    pub vram_we: Option<usize>,
    pub zpram_addr: Option<usize>,
    pub zpram_we: Option<usize>,
    pub wram_addr: Option<usize>,
    pub wram_we: Option<usize>,
    pub lcd_ce: Option<usize>,
    pub lcd_enable: Option<usize>,
    pub lcd_vsync: Option<usize>,
    pub lcd_data: Option<usize>,
}

pub trait GbModel {
    type Word: Copy + Into<u128> + From<u8>;
    fn signals(&mut self) -> &mut [Self::Word];
    fn settle(&mut self);
    fn edge(&mut self);
}

pub struct GbBus<'a> {
    pub rom: &'a [u8],
    pub boot_rom: &'a [u8],
    pub framebuffer: &'a mut [u8],
    pub state: &'a mut GbState,
    // Mirrors for the debugger. They never drive the simulated memory outputs.
    pub vram: &'a mut [u8],
    pub zpram: &'a mut [u8],
    pub wram: &'a mut [u8],
}

#[inline]
fn read<T: Copy + Into<u128>>(signals: &[T], pin: Option<usize>) -> usize {
    pin.map_or(0, |idx| signals[idx].into() as usize)
}

#[inline]
fn drive<T: From<u8>>(signals: &mut [T], pin: Option<usize>, data: u8) {
    if let Some(idx) = pin {
        signals[idx] = T::from(data);
    }
}

impl GbBus<'_> {
    #[inline]
    fn sample_lcd<T: Copy + Into<u128>>(&mut self, signals: &[T], ports: &GbPorts) {
        let enable = read(signals, ports.lcd_enable) as u32;
        let vsync = read(signals, ports.lcd_vsync) as u32;
        let lcd = &mut self.state.lcd;
        // Consecutive display dots can keep lcd_clkena high. Only older
        // tops without either clock enable require edge detection.
        let sample = match ports.lcd_ce.or(ports.ce) {
            Some(index) => signals[index].into() != 0,
            None => lcd.prev_clkena == 0,
        };
        // As in the HDL capture path, the sync edge starts a new frame
        // and consumes no pixel even when the previous enable is still high.
        if vsync != 0 && lcd.prev_vsync == 0 {
            lcd.x = 0;
            lcd.y = 0;
            lcd.frame_count += 1;
        } else if enable != 0 && sample && lcd.y < 144 {
            let idx = (lcd.y * 160 + lcd.x) as usize;
            self.framebuffer[idx] = (read(signals, ports.lcd_data) & 3) as u8;
            lcd.x += 1;
            if lcd.x == 160 {
                lcd.x = 0;
                lcd.y += 1;
            }
        }
        lcd.prev_clkena = enable;
        lcd.prev_vsync = vsync;
    }

    #[inline]
    fn respond<T: Copy + Into<u128> + From<u8>>(
        &mut self,
        signals: &mut [T],
        ports: &GbPorts,
        sample: bool,
    ) {
        let addr = read(signals, ports.addr) | (read(signals, ports.a15) << 15);
        let data = self.state.cartridge(
            self.rom,
            addr,
            sample && read(signals, ports.cart_wr) != 0,
            read(signals, ports.cart_di) as u8,
            sample && read(signals, ports.reset) != 0,
        );
        let response = if read(signals, ports.cart_rd) != 0 {
            data
        } else {
            0xff
        };
        drive(signals, ports.cart_do, response);
        let boot_addr = read(signals, ports.boot_addr) & 255;
        if let Some(&byte) = self.boot_rom.get(boot_addr) {
            drive(signals, ports.boot_do, byte);
        }
    }

    #[inline]
    fn mirror_writes<T: Copy + Into<u128>>(&mut self, signals: &[T], ports: &GbPorts) {
        let byte = read(signals, ports.cpu_do) as u8;
        for (mem, enable, addr) in [
            (&mut self.vram, ports.vram_we, ports.vram_addr),
            (&mut self.zpram, ports.zpram_we, ports.zpram_addr),
            (&mut self.wram, ports.wram_we, ports.wram_addr),
        ] {
            if read(signals, enable) != 0 {
                if let Some(value) = mem.get_mut(read(signals, addr)) {
                    *value = byte;
                }
            }
        }
    }

    #[inline(always)]
    pub fn run<M: GbModel>(&mut self, model: &mut M, ports: &GbPorts, n: usize) -> GbCycleResult {
        self.run_batch(model, ports, n, false)
    }

    // Live display can consume a frame at the leading edge of VBlank. Keep
    // exact stepping (and all native callers) independent of the LCD period.
    #[inline(always)]
    pub fn run_batch<M: GbModel>(
        &mut self,
        model: &mut M,
        ports: &GbPorts,
        n: usize,
        stop_at_frame: bool,
    ) -> GbCycleResult {
        let Some(clock) = ports.clk else {
            return GbCycleResult::default();
        };
        let start = self.state.lcd.frame_count;
        let mut cycles_run = n;
        for dot in 0..n {
            let signals = model.signals();
            signals[clock] = M::Word::from(0);
            drive(signals, ports.speedup, 1);
            // The imported wrapper exposes the reference clock divider as
            // three inputs. The handwritten top owns its divider internally.
            let phase = self.state.clock_phase;
            drive(signals, ports.ce, u8::from(phase == 0));
            drive(signals, ports.ce_n, u8::from(phase == 4));
            drive(signals, ports.ce_2x, u8::from((phase & 3) == 0));
            self.state.clock_phase = (phase + 1) & 7;
            // The imported PPU clocks LCDC and LYC from !clk_sys. Evaluating
            // combinational logic alone here would consume that edge without
            // sampling either register.
            model.edge();
            self.respond(model.signals(), ports, true);
            self.mirror_writes(model.signals(), ports);
            model.signals()[clock] = M::Word::from(1);
            model.edge();
            self.sample_lcd(model.signals(), ports);
            if stop_at_frame && self.state.lcd.frame_count != start {
                cycles_run = dot + 1;
                break;
            }
        }
        // Expose the current address response to probes between batches.
        // Never clock a second write while settling the external data pins.
        if n != 0 {
            self.respond(model.signals(), ports, false);
            model.settle();
        }
        GbCycleResult {
            cycles_run,
            frames_completed: (self.state.lcd.frame_count - start) as u32,
        }
    }
}
