// The compiler stores byte memories after the last named signal.
const MAGIC: &[u8; 4] = b"GBS\x02";
include!("../../../../common/gameboy_core_checkpoint.rs");

fn checked_ram_len(core: &CoreSimulator) -> Option<usize> {
    core.ir
        .memories
        .iter()
        .all(|mem| mem.width == 8)
        .then(|| core.signals.len() - core.signal_count())
}

fn memory_cells(core: &CoreSimulator) -> impl Iterator<Item = &u128> {
    core.signals[core.signal_count()..].iter()
}

fn memory_cells_mut(core: &mut CoreSimulator) -> impl Iterator<Item = &mut u128> {
    let count = core.signal_count();
    core.signals[count..].iter_mut()
}
