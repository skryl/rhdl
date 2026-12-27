// Both narrow IR engines use the same validated byte stream for live
// Game Boy state. Do not expose native pointers, ROM storage or padding.
pub const RUNNER_MEM_SPACE_GAMEBOY_CHECKPOINT: c_uint = 11;

unsafe fn runner_gameboy_checkpoint(
    core: &mut CoreSimulator,
    gb: &mut GameBoyExtension,
    op: c_uint,
    offset: usize,
    data: *mut u8,
    len: usize,
) -> usize {
    if offset != 0 {
        return 0;
    }
    match op {
        RUNNER_MEM_OP_READ => {
            let Some(bytes) = gb.save_checkpoint(core) else {
                return 0;
            };
            if len < bytes.len() {
                return 0;
            }
            ptr::copy_nonoverlapping(bytes.as_ptr(), data, bytes.len());
            bytes.len()
        }
        RUNNER_MEM_OP_LOAD if Some(len) == gb.checkpoint_len(core) => {
            let bytes = slice::from_raw_parts(data, len);
            gb.load_checkpoint(core, bytes).map_or(0, |_| len)
        }
        _ => 0,
    }
}
