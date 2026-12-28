fn gb_address(addr: usize) -> Option<(c_uint, usize)> {
    match addr {
        0x0000..=0x7fff => Some((RUNNER_MEM_SPACE_ROM, addr)),
        0x8000..=0x9fff => Some((RUNNER_MEM_SPACE_VRAM, addr - 0x8000)),
        0xc000..=0xfdff => Some((RUNNER_MEM_SPACE_WRAM, (addr - 0xc000) & 0x1fff)),
        0xff80..=0xfffe => Some((RUNNER_MEM_SPACE_ZPRAM, addr - 0xff80)),
        _ => None,
    }
}
