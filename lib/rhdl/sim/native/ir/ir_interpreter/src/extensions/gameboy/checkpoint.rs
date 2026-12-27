// The interpreter keeps each memory in its own array. Its states are
// private to this backend and cannot be loaded as compiler checkpoints.
const MAGIC: &[u8; 4] = b"GBI\x02";
include!("../../../../common/gameboy_core_checkpoint.rs");

fn checked_ram_len(core: &CoreSimulator) -> Option<usize> {
    let mut len: usize = 0;
    for index in 0..core.memory_arrays.len() {
        let (depth, width) = core.memory_layout(index)?;
        if width != 8 {
            return None;
        }
        len = len.checked_add(depth)?;
    }
    Some(len)
}

fn memory_cells(core: &CoreSimulator) -> impl Iterator<Item = &u128> {
    core.memory_arrays.iter().flatten()
}

fn memory_cells_mut(core: &mut CoreSimulator) -> impl Iterator<Item = &mut u128> {
    core.memory_arrays.iter_mut().flatten()
}
