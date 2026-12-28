//! Game Boy code generation using the same cartridge and LCD implementation as the live engines.
type GbWord = u128;
#[path = "../../../../common/gameboy_bus.rs"]
mod bus;
mod checkpoint;
include!("../../../../common/gameboy.rs");
include!("../../../../common/gameboy_live.rs");

impl GameBoyExtension {
    /// Run batched Game Boy cycles
    pub fn run_gb_cycles(&mut self, core: &mut CoreSimulator, n: usize) -> GbCycleResult {
        if !core.compiled {
            return GbCycleResult::default();
        }

        // The inline batch ABI passes narrow register words. Models with
        // wider palette or cartridge state need the core's full clock
        // schedule, which still calls the compiled evaluator on each edge.
        if core.compiled_tick().is_none() {
            return self.run_on_model(core, n);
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
                (&mut self.state as *mut GbState).cast::<crate::aot_generated::GbState>(),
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
                lcd_state: *mut GbState,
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

            let func: libloading::Symbol<RunGbCyclesFn> = lib
                .get(b"run_gb_cycles")
                .expect("run_gb_cycles function not found - is this a Game Boy IR?");

            let result = func(
                core.signals.as_mut_ptr(),
                core.signals.len(),
                n,
                core.prev_clock_values.as_mut_ptr(),
                core.next_regs.as_mut_ptr(),
                self.framebuffer.as_mut_ptr(),
                &mut self.state,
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

    /// Specialize the same host bus for the statically scheduled design.
    pub fn generate_code(core: &CoreSimulator) -> String {
        Self::generate_with_ports(core, &GbPorts::new(core))
    }

    pub fn generate_for_model(&self, core: &CoreSimulator) -> String {
        Self::generate_with_ports(core, &self.ports)
    }

    fn generate_with_ports(core: &CoreSimulator, ports: &GbPorts) -> String {
        let num_clocks = core.clock_indices.len().max(1);
        let num_regs = core.seq_targets.len().max(1);
        let bus = include_str!("../../../../common/gameboy_bus.rs");
        let clocks = &core.clock_indices;
        format!(
            r#"
mod gb_bus {{
    {bus}
}}
pub use gb_bus::{{GbCycleResult, GbState}};
#[no_mangle]
pub unsafe extern "C" fn run_gb_cycles(
    signals: *mut u128,
    signals_len: usize,
    n: usize,
    old_clocks: *mut u128,
    next_regs: *mut u128,
    framebuffer: *mut u8,
    state: *mut GbState,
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
) -> GbCycleResult {{
    use gb_bus::{{GbBus, GbModel, GbPorts}};
    struct Compiled<'a> {{
        signals: &'a mut [u128],
        old_clocks: &'a mut [u128; {num_clocks}],
        next_regs: &'a mut [u128; {num_regs}],
    }}

    impl GbModel for Compiled<'_> {{
        type Word = u128;

        #[inline(always)]
        fn signals(&mut self) -> &mut [u128] {{ self.signals }}

        #[inline(always)]
        fn settle(&mut self) {{
            unsafe {{ evaluate_inline(self.signals, std::ptr::null(), std::ptr::null()) }};
            let clocks: &[usize] = &{clocks:?};
            for (slot, &idx) in clocks.iter().enumerate() {{
                self.old_clocks[slot] = self.signals[idx];
            }}
        }}

        #[inline(always)]
        fn edge(&mut self) {{
            unsafe {{
                tick(self.signals.as_mut_ptr(), self.signals.len(), self.old_clocks.as_mut_ptr(),
                     self.next_regs.as_mut_ptr(), false);
            }}
        }}
    }}

    let mut model = Compiled {{
        signals: std::slice::from_raw_parts_mut(signals, signals_len),
        old_clocks: &mut *(old_clocks as *mut [u128; {num_clocks}]),
        next_regs: &mut *(next_regs as *mut [u128; {num_regs}]),
    }};
    let mut bus = GbBus {{
        rom: std::slice::from_raw_parts(rom, rom_len),
        boot_rom: std::slice::from_raw_parts(boot_rom, boot_rom_len),
        framebuffer: std::slice::from_raw_parts_mut(framebuffer, 160 * 144),
        state: &mut *state,
        vram: std::slice::from_raw_parts_mut(vram, vram_len),
        zpram: std::slice::from_raw_parts_mut(zpram, zpram_len),
        wram: std::slice::from_raw_parts_mut(wram, wram_len),
    }};
    const PORTS: GbPorts = {ports:?};
    bus.run(&mut model, &PORTS, n)
}}
"#
        )
    }
}
