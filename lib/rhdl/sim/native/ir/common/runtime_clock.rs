// Shared by the interpreter, JIT and dynamic compiler fallback. The generated
// tick helper implements this same schedule with statically indexed registers.
impl CoreSimulator {
    #[inline]
    fn tick_scheduled(&mut self) {
        // Record edges before writing any registers. In particular a clock can
        // be the direct output of a register, with no intervening combinational
        // assignment. Each domain can fire at most once in a tick.
        self.settle_combinational();
        for _ in 0..10 {
            let mut any = false;
            for (slot, &clock) in self.clock_indices.iter().enumerate() {
                let rising = self.prev_clock_values[slot] == 0 && self.signals[clock] == 1;
                self.tick_rising_clocks[slot] = rising;
                any |= rising;
            }
            if !any {
                break;
            }

            // A synchronous read sees the pre-write word. A derived edge
            // samples the values committed by the previous clock domain.
            self.sample_next_regs();
            self.apply_write_ports_on_edge();
            for slot in 0..self.clock_indices.len() {
                if !self.tick_rising_clocks[slot] {
                    continue;
                }
                self.prev_clock_values[slot] = 1;
                for i in 0..self.clock_domain_assigns[slot].len() {
                    let (seq, target) = self.clock_domain_assigns[slot][i];
                    self.commit_sample(seq, target);
                }
            }
            self.settle_combinational();
        }
        for (slot, &clock) in self.clock_indices.iter().enumerate() {
            self.prev_clock_values[slot] = self.signals[clock];
        }
    }

    // Extensions can supply explicit previous clock levels before calling.
    #[inline(always)]
    pub fn tick_forced(&mut self) {
        self.tick();
    }
}
