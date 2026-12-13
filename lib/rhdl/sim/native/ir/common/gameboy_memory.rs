// Included by each native runner ABI. Keep cartridge mapping and debugger
// access identical across the live engines and compiled designs.
fn gb_address(addr: usize) -> Option<(c_uint, usize)> {
    match addr {
        0x0000..=0x7fff => Some((RUNNER_MEM_SPACE_ROM, addr)),
        0x8000..=0x9fff => Some((RUNNER_MEM_SPACE_VRAM, addr - 0x8000)),
        0xc000..=0xfdff => Some((RUNNER_MEM_SPACE_WRAM, (addr - 0xc000) & 0x1fff)),
        0xff80..=0xfffe => Some((RUNNER_MEM_SPACE_ZPRAM, addr - 0xff80)),
        _ => None,
    }
}

// The caller validates both pointers and the byte count. An explicit
// debugger write updates the circuit memory as well as its external mirror.
// Normal simulation observes RAM writes without forcing any internal wires.
unsafe fn runner_gameboy_mem(
    core: &mut CoreSimulator,
    gb: &mut GameBoyExtension,
    op: c_uint,
    space: c_uint,
    offset: usize,
    data: *mut u8,
    len: usize,
) -> usize {
    let mapped = space == RUNNER_MEM_SPACE_MAIN;
    if !matches!(
        op,
        RUNNER_MEM_OP_READ | RUNNER_MEM_OP_LOAD | RUNNER_MEM_OP_WRITE
    ) {
        return 0;
    }

    let mut copied = 0;
    while copied < len {
        let addr = offset.wrapping_add(copied);
        let (region, base) = if mapped {
            match gb_address(addr & 0xffff) {
                Some(pair) => pair,
                None if op == RUNNER_MEM_OP_READ => {
                    *data.add(copied) = 0xff;
                    copied += 1;
                    continue;
                }
                None => break,
            }
        } else {
            (space, addr)
        };
        if mapped && region == RUNNER_MEM_SPACE_ROM {
            if op != RUNNER_MEM_OP_READ {
                break;
            }
            *data.add(copied) = gb.read_cartridge(base);
            copied += 1;
            continue;
        }

        let (image, name) = match region {
            RUNNER_MEM_SPACE_VRAM => (&mut gb.vram, "gb_core__vram0__mem"),
            RUNNER_MEM_SPACE_WRAM => (&mut gb.wram, "gb_core__wram__mem"),
            RUNNER_MEM_SPACE_ZPRAM => (&mut gb.zpram, "gb_core__zpram__mem"),
            RUNNER_MEM_SPACE_BOOT_ROM => (&mut gb.boot_rom, ""),
            RUNNER_MEM_SPACE_ROM => (&mut gb.rom, ""),
            RUNNER_MEM_SPACE_FRAMEBUFFER if op == RUNNER_MEM_OP_READ => (&mut gb.framebuffer, ""),
            _ => break,
        };
        let Some(rest) = image.get_mut(base..) else {
            break;
        };
        // A mapped transfer can cross into a different memory space.
        let chunk = if mapped {
            1
        } else {
            (len - copied).min(rest.len())
        };
        if chunk == 0 || rest.is_empty() {
            break;
        }
        if op == RUNNER_MEM_OP_READ {
            ptr::copy_nonoverlapping(rest.as_ptr(), data.add(copied), chunk);
        } else {
            let bytes = slice::from_raw_parts(data.add(copied), chunk);
            rest[..chunk].copy_from_slice(bytes);
            if !name.is_empty() {
                if let Some(&idx) = core.memory_name_to_idx.get(name) {
                    core.write_memory_bytes(idx, base, bytes);
                }
            }
        }
        copied += chunk;
    }
    copied
}
