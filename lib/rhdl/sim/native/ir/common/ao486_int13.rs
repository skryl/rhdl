//! Private INT 13h bridge used by the DOS bootstrap.

pub(super) const SS: u16 = 0x0f18;
pub(super) const SP_HI: u16 = 0x0f1b;

// The DOS stub saves ES, DX, CX, BX, AX, BP above the CPU's IP, CS and FLAGS.
const FRAME_BYTES: u16 = 9 * 2;

#[derive(Default)]
pub(super) struct InterruptFrame([Option<u8>; 4]);

impl InterruptFrame {
    pub(super) fn write(&mut self, port: u16, byte: u8) {
        self.0[(port - SS) as usize] = Some(byte);
    }

    pub(super) fn contains(&self, address: usize) -> bool {
        let [Some(ss_lo), Some(ss_hi), Some(sp_lo), Some(sp_hi)] = self.0 else {
            return false;
        };
        let base = usize::from(u16::from_le_bytes([ss_lo, ss_hi])) << 4;
        let sp = u16::from_le_bytes([sp_lo, sp_hi]);
        // SP wraps within its 64 KiB segment, even when the disk buffer is linear.
        u16::try_from(address.wrapping_sub(base))
            .is_ok_and(|offset| offset.wrapping_sub(sp) < FRAME_BYTES)
    }
}

#[cfg(test)]
mod tests {
    use super::super::*;

    fn read_sector(ext: &mut Ao486Extension, segment: u16, offset: u16) {
        ext.write_io_value(DOS_INT13_PORT_AX, 2, 0x0201);
        ext.write_io_value(DOS_INT13_PORT_CX, 2, 1);
        ext.write_io_value(DOS_INT13_PORT_ES, 2, segment.into());
        ext.write_io_value(DOS_INT13_PORT_BX, 2, offset.into());
        ext.write_io_value(DOS_INT13_PORT_TRIGGER, 1, 0);
        assert_eq!(ext.dos_int13_result_flags, 0);
        assert_eq!(ext.dos_int13_result_ax, 1);
    }

    fn core() -> CoreSimulator {
        // This fixture exercises interrupt frames without compiling a CPU.
        CoreSimulator::new(r#"{"circt_json_version":1,"modules":[{
            "name":"test","ports":[{"name":"clk","direction":"in","width":1}]
        }]}"#).unwrap()
    }

    #[test]
    fn a_missing_or_incomplete_frame_does_not_protect_address_zero() {
        let mut ext = Ao486Extension::new(&core());
        ext.load_disk(&[0xaa; 512], 0);
        ext.write_io_value(0x0f18, 2, 0);
        ext.write_io_value(0x0f1a, 2, 0);
        read_sector(&mut ext, 0, 0);
        assert_eq!(ext.memory.get(&0), None);
        assert_eq!(ext.memory.get(&18), Some(&0xaa));

        ext.write_io_value(0x0f18, 2, 0);
        read_sector(&mut ext, 0, 0);
        assert_eq!(ext.memory.get(&0), Some(&0xaa));
    }

    #[test]
    fn disk_read_excludes_only_the_current_interrupt_frame() {
        let mut ext = Ao486Extension::new(&core());
        let data: Vec<u8> = (0..512).map(|i| i as u8).collect();
        ext.load_disk(&data, 0);
        ext.load_memory(&[0xff; 512], 0x7000);
        ext.write_io_value(0x0f18, 2, 0x06f0);
        ext.write_io_value(0x0f1a, 2, 0x0110);
        read_sector(&mut ext, 0x0700, 0);
        let mut actual = [0; 512];
        ext.read_memory(0x7000, &mut actual, false);
        let mut expected = data.clone();
        expected[16..34].fill(0xff);
        assert_eq!(actual.as_slice(), expected);

        read_sector(&mut ext, 0x0700, 0);
        ext.read_memory(0x7000, &mut actual, false);
        assert_eq!(actual.as_slice(), data);
    }

    #[test]
    fn frame_wraps_with_sp_inside_ss_and_is_cleared_on_reset() {
        let mut core = core();
        let mut ext = Ao486Extension::new(&core);
        ext.load_disk(&[0xaa; 512], 0);
        for offset in [0xff00, 0] {
            ext.write_io_value(0x0f18, 2, 0x0700);
            ext.write_io_value(0x0f1a, 2, 0xfff8);
            read_sector(&mut ext, 0x0700, offset);
        }
        assert_eq!(ext.memory.get(&0x16ff7), Some(&0xaa));
        assert_eq!(ext.memory.get(&0x16ff8), None);
        assert_eq!(ext.memory.get(&0x17000), Some(&0xaa));
        assert_eq!(ext.memory.get(&0x7009), None);
        assert_eq!(ext.memory.get(&0x700a), Some(&0xaa));

        ext.write_io_value(0x0f18, 2, 0x0700);
        ext.write_io_value(0x0f1a, 2, 0);
        ext.reset_core(&mut core);
        read_sector(&mut ext, 0x0700, 0);
        assert_eq!(ext.memory.get(&0x7009), Some(&0xaa));
    }
}
