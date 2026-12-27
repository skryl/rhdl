//! One outstanding Avalon read for the native AO486 runners.

#[derive(Clone, Copy)]
pub(super) struct ReadBurst {
    byte_address: u64,
    beats_left: usize,
    wait_cycles: u8,
}

impl ReadBurst {
    pub(super) fn new(word_address: u64, beats: usize) -> Self {
        // Latch the accepted bus address. An eight-word instruction-cache
        // fill needs one extra cycle to select its replacement way.
        Self {
            byte_address: word_address << 2,
            beats_left: beats.max(1),
            wait_cycles: if beats == 8 { 2 } else { 1 },
        }
    }

    pub(super) fn response_address(self) -> Option<u64> {
        (self.wait_cycles == 0).then_some(self.byte_address)
    }

    // Called at the end of every active cycle, including the request cycle.
    pub(super) fn advance(mut self) -> Option<Self> {
        if self.wait_cycles > 0 {
            self.wait_cycles -= 1;
        } else {
            self.beats_left -= 1;
            self.byte_address += 4;
        }
        (self.beats_left > 0).then_some(self)
    }
}
