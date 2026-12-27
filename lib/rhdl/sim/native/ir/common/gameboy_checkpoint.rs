// This portion of a checkpoint is independent of the hardware evaluator.
// Keep the format byte-oriented so padding and host word sizes never leak.
const HEADER: usize = 4 + 8 + 8;

impl GbState {
    fn write_header(&self, magic: &[u8; 4], data: &mut [u8]) {
        let lcd = self.lcd;
        data[..4].copy_from_slice(magic);
        data[4..12].copy_from_slice(&[
            lcd.x as u8,
            lcd.y as u8,
            lcd.prev_clkena as u8,
            lcd.prev_vsync as u8,
            self.bank_low,
            self.bank_high,
            self.banking_mode,
            self.clock_phase,
        ]);
        data[12..HEADER].copy_from_slice(&lcd.frame_count.to_le_bytes());
    }

    fn read_header(magic: &[u8; 4], data: &[u8]) -> Option<Self> {
        if data.len() < HEADER || !data.starts_with(magic) {
            return None;
        }
        let lcd = GbLcdState {
            x: data[4].into(),
            y: data[5].into(),
            prev_clkena: data[6].into(),
            prev_vsync: data[7].into(),
            frame_count: u64::from_le_bytes(data[12..HEADER].try_into().ok()?),
        };
        // Validate the bus state before mutating the running simulation.
        if lcd.x >= 160
            || lcd.y > 144
            || lcd.prev_clkena > 1
            || lcd.prev_vsync > 1
            || lcd.frame_count > u32::MAX.into()
            || data[8] > 31
            || data[9] > 3
            || data[10] > 1
            || data[11] > 7
        {
            return None;
        }
        Some(GbState {
            lcd,
            bank_low: data[8],
            bank_high: data[9],
            banking_mode: data[10],
            clock_phase: data[11],
        })
    }
}
