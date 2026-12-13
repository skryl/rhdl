impl GbModel for CoreSimulator {
    type Word = GbWord;

    #[inline]
    fn signals(&mut self) -> &mut [Self::Word] {
        &mut self.signals
    }

    #[inline]
    fn settle(&mut self) {
        self.evaluate();
    }

    #[inline]
    fn rise(&mut self, clock: usize) {
        self.signals[clock] = 1;
        self.tick();
    }
}

impl GameBoyExtension {
    pub fn run_gb_cycles(&mut self, core: &mut CoreSimulator, n: usize) -> GbCycleResult {
        let mut bus = GbBus {
            rom: &self.rom,
            boot_rom: &self.boot_rom,
            framebuffer: &mut self.framebuffer,
            state: &mut self.state,
            vram: &mut self.vram,
            zpram: &mut self.zpram,
            wram: &mut self.wram,
        };
        bus.run(core, &self.ports, n)
    }
}
