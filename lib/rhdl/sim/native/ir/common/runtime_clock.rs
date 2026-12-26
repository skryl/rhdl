// Shared by the interpreter, JIT and dynamic compiler fallback. The generated
// tick helper implements this same schedule with statically indexed registers.
impl CoreSimulator {
    #[inline]
    pub fn tick(&mut self) {
        self.tick_mode(false);
    }

    // Inputs other than the clock must still match the last low-phase
    // evaluate(). Derived clocks and combinational uses of the clock
    // require the full scheduler. Only runners that return to low and
    // evaluate before sampling any outputs may defer the final settle.
    #[inline]
    pub(crate) fn tick_from_settled_low(&mut self, clock: usize, settle_outputs: bool) {
        let settled = self.direct_clock.first() == Some(&clock);
        if settled {
            for &index in &self.direct_clock {
                self.signals[index] = 1;
            }
        }
        self.tick_mode(settled);
        if settled && settle_outputs {
            self.evaluate();
        }
    }

    // The input mux alone cannot remember a pulse between clock edges.
    // Sample controls together, update the registers, then propagate the
    // new values. Each control can change its constant targets only once
    // per settle, including when one reset drives another.
    #[inline]
    fn settle_async_resets(&mut self) {
        for _ in 0..self.async_resets.len() {
            let mut any = false;
            for reset in &mut self.async_resets {
                reset.asserted = (self.signals[reset.signal] != 0) != reset.active_low;
                any |= reset.asserted;
            }
            if !any {
                return;
            }
            let mut changed = false;
            for group in 0..self.async_resets.len() {
                if !self.async_resets[group].asserted {
                    continue;
                }
                for index in 0..self.async_resets[group].targets.len() {
                    let (target, value) = &self.async_resets[group].targets[index];
                    let width = self.widths[*target];
                    if self.signal_runtime_value(*target, width) != *value {
                        self.store_signal_runtime_value(*target, width, value.clone());
                        changed = true;
                    }
                }
            }
            if !changed {
                return;
            }
            self.evaluate_no_clock_capture();
        }
    }

    #[inline]
    fn tick_scheduled(&mut self, settled: bool) {
        // Record edges before writing any registers. In particular a clock can
        // be the direct output of a register, with no intervening combinational
        // assignment. Each domain can fire at most once in a tick.
        if !settled {
            self.settle_combinational();
        }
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
            if settled {
                break;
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
