//! WebAssembly runner ABI for the two external Game Boy simulators. The
//! circuit owns its registers and RAM. All three backends share the Rust
//! bus, LCD sampling and mapped cartridge implementation.
#![no_std]

use core::{
    ffi::{c_char, c_uint, c_void, CStr},
    mem, ptr, slice,
};
#[path = "../common/gameboy_bus.rs"]
mod bus;
use bus::{GbBus, GbCycleResult, GbLcdState, GbModel, GbPorts, GbState};
include!("../common/gameboy_checkpoint.rs");
include!("../common/gameboy_address.rs");

// Generated from the ports of the actual CIRCT design.
include!(env!("RHDL_GB_PORTS"));

const RUNNER_MEM_SPACE_ROM: c_uint = 1;
const RUNNER_MEM_SPACE_VRAM: c_uint = 3;
const RUNNER_MEM_SPACE_ZPRAM: c_uint = 4;
const RUNNER_MEM_SPACE_WRAM: c_uint = 5;
const LCD_SIZE: usize = 160 * 144;
const RUN_TO_FRAME: u32 = 2;
const SET_SCHEDULE: u32 = 7;
const KIND: u32 = 3;
const CHECKPOINT: u32 = 11;

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    core::arch::wasm32::unreachable()
}

extern "C" {
    fn calloc(count: usize, size: usize) -> *mut c_void;
    fn free(ptr: *mut c_void);
    fn model_create() -> *mut c_void;
    fn model_destroy(model: *mut c_void);
    fn model_eval(model: *mut c_void, pins: *mut u32, phase: u32) -> bool;
    fn model_observe(model: *mut c_void, pins: *mut u32);
    fn model_ram(model: *mut c_void, bank: u32) -> *mut u8;
    fn model_save(model: *mut c_void, out: *mut u8, capacity: usize) -> usize;
    fn model_load(model: *mut c_void, bytes: *const u8, len: usize) -> bool;
}

struct Circuit {
    model: *mut c_void,
    pins: [u32; SIGNALS.len()],
    scheduled: bool,
    in_batch: bool,
    guards_held: bool,
}

impl Circuit {
    #[inline]
    fn eval(&mut self, phase: u32) {
        self.guards_held = unsafe { model_eval(self.model, self.pins.as_mut_ptr(), phase) };
    }
}

impl GbModel for Circuit {
    type Word = u32;
    fn signals(&mut self) -> &mut [u32] {
        &mut self.pins
    }
    fn settle(&mut self) {
        // Re-enter the ordinary model with coherent probes at every batch
        // boundary. Explicit debugger evaluation never executes a fast edge.
        self.eval(if self.in_batch { 2 } else { 0 });
        self.in_batch = false;
    }
    fn edge(&mut self) {
        if !self.in_batch {
            // The first low edge settles all inputs, including changes by
            // the debugger. The bus owns the input pins until settle().
            self.eval(0);
            self.in_batch = self.scheduled;
        } else if self.pins[CLOCK] != 0 {
            // This board's generated schedule only accepts positive edges.
            // The bus still observes every low phase and cartridge response.
            // Only a preceding scheduled dot within this same batch can
            // establish that some entry guards are still true.
            self.eval(if self.guards_held { 3 } else { 1 });
        }
    }
}

// All fields admit a zero bit pattern. Allocate in place instead of putting a
// two-megabyte cartridge on the WASM stack.
pub struct Board {
    circuit: Circuit,
    // Execution policy belongs to the client, never to a saved game.
    plain: bool,
    state: GbState,
    boot: [u8; 256],
    rom: [u8; 2 * 1024 * 1024],
    lcd: [u8; LCD_SIZE],
}

impl Board {
    fn run(&mut self, dots: usize, stop_at_frame: bool) -> GbCycleResult {
        let mut bus = GbBus {
            rom: &self.rom,
            boot_rom: &self.boot,
            framebuffer: &mut self.lcd,
            state: &mut self.state,
            // The debugger can read model RAM directly.
            vram: &mut [],
            wram: &mut [],
            zpram: &mut [],
        };
        self.circuit.scheduled = SCHEDULE_AVAILABLE
            && !self.plain
            && dots > 1
            && schedule_inputs(&self.circuit.pins);
        let result = if stop_at_frame {
            bus.run_batch(&mut self.circuit, &PORTS, dots, true)
        } else {
            bus.run(&mut self.circuit, &PORTS, dots)
        };
        // Sample debugger-only outputs once, outside the dot loop.
        unsafe { model_observe(self.circuit.model, self.circuit.pins.as_mut_ptr()) }
        result
    }

    fn checkpoint(&mut self, op: u32, data: &mut [u8]) -> usize {
        let size = data.len();
        let fixed = HEADER + 4 * SIGNALS.len();
        if size <= fixed + LCD_SIZE {
            return 0;
        }
        let (fields, payload) = data.split_at_mut(fixed);
        let (head, pins) = fields.split_at_mut(HEADER);
        if op == 1 {
            let len = unsafe {
                model_save(
                    self.circuit.model,
                    payload.as_mut_ptr(),
                    payload.len() - LCD_SIZE,
                )
            };
            if len == 0 {
                return 0;
            }
            self.state.write_header(MAGIC, head);
            for (word, value) in pins.chunks_exact_mut(4).zip(self.circuit.pins) {
                word.copy_from_slice(&value.to_le_bytes());
            }
            payload[len..len + LCD_SIZE].copy_from_slice(&self.lcd);
            return fixed + len + LCD_SIZE;
        }
        if op != 0 {
            return 0;
        }
        let Some(state) = GbState::read_header(MAGIC, head) else {
            return 0;
        };
        let (model, lcd) = payload.split_at(payload.len() - LCD_SIZE);
        let mut levels = [0; SIGNALS.len()];
        for ((word, level), &(_, bits, _)) in pins.chunks_exact(4).zip(&mut levels).zip(SIGNALS) {
            *level = u32::from_le_bytes(word.try_into().unwrap());
            if *level >> bits != 0 {
                return 0;
            }
        }
        if lcd.iter().any(|&pixel| pixel > 3)
            || !unsafe { model_load(self.circuit.model, model.as_ptr(), model.len()) }
        {
            return 0;
        }
        self.state = state;
        self.circuit.pins = levels;
        self.lcd.copy_from_slice(lcd);
        size
    }

    // The RAM arrays are owned by this board's model and remain in place until
    // reset. The generated adapter checks their layouts at build time.
    fn memory(&mut self, region: u32, offset: usize, read: bool) -> Option<&mut [u8]> {
        match region {
            1 => self.rom.get_mut(offset..),
            2 => self.boot.get_mut(offset..),
            6 if read => self.lcd.get_mut(offset..),
            3..=5 => {
                let (bank, start, limit) = match region {
                    3 if offset < 0x4000 => ((offset / 8192) as u32, offset % 8192, 8192),
                    4 => (2, offset, 128),
                    5 => (3, offset, 8192),
                    _ => return None,
                };
                let ram = unsafe { model_ram(self.circuit.model, bank) };
                if ram.is_null() {
                    return None;
                }
                unsafe { slice::from_raw_parts_mut(ram, limit) }.get_mut(start..)
            }
            _ => None,
        }
    }
}

// The JS adapter supplies a live board, allocated buffers and writable output
// pointers for the duration of each call, as for the other WASM runners.
#[no_mangle]
pub unsafe extern "C" fn sim_wasm_alloc(len: usize) -> *mut c_void {
    calloc(1, len)
}
#[no_mangle]
pub unsafe extern "C" fn sim_wasm_dealloc(data: *mut c_void, _: usize) {
    free(data);
}
#[no_mangle]
pub unsafe extern "C" fn sim_free_error(data: *mut c_void) {
    free(data);
}

#[no_mangle]
pub unsafe extern "C" fn sim_create(_: *const u8, _: usize, _: u32, _: *mut u32) -> *mut Board {
    let board = calloc(1, mem::size_of::<Board>()).cast::<Board>();
    if !board.is_null() {
        (*board).circuit.model = model_create();
        (*board).rom.fill(0xff);
    }
    board
}

#[no_mangle]
pub unsafe extern "C" fn sim_destroy(board: *mut Board) {
    if !board.is_null() {
        model_destroy((*board).circuit.model);
        free(board.cast());
    }
}

#[no_mangle]
pub extern "C" fn sim_get_caps(_: &Board, flags: &mut u32) -> u32 {
    *flags = 1 | (1 << 4); // indexed signals and a built-in runner
    1
}

#[no_mangle]
pub unsafe extern "C" fn sim_signal(
    board: &mut Board,
    op: u32,
    name: *const c_char,
    index: usize,
    value: u32,
    out: &mut u32,
) -> u32 {
    let i = match op {
        4 | 5 => index,
        _ if !name.is_null() => {
            let key = CStr::from_ptr(name).to_bytes();
            let Some(i) = SIGNALS.iter().position(|s| s.0.as_bytes() == key) else {
                return 0;
            };
            i
        }
        _ => return 0,
    };
    let Some(&(_, width, input)) = SIGNALS.get(i) else {
        return 0;
    };
    let level = &mut board.circuit.pins[i];
    *out = match op {
        0 => 1,
        1 => i as u32,
        2 | 4 => *level,
        3 | 5 if input => {
            *level = value & ((1 << width) - 1);
            *level
        }
        6 => width,
        _ => return 0,
    };
    1
}

#[no_mangle]
pub unsafe extern "C" fn sim_exec(
    board: &mut Board,
    op: u32,
    count: usize,
    _: u32,
    out: &mut u32,
    _: *mut u32,
) -> u32 {
    let circuit = &mut board.circuit;
    *out = match op {
        0..=2 => {
            circuit.settle();
            model_observe(circuit.model, circuit.pins.as_mut_ptr());
            0
        }
        5 => {
            model_destroy(circuit.model);
            circuit.model = model_create();
            circuit.pins.fill(0);
            board.state = GbState::default();
            board.lcd.fill(0);
            0
        }
        6 => {
            board.run(count, false);
            count as u32
        }
        7 => SIGNALS.len() as u32,
        8 => 0, // no register enumeration on these backends
        9 | 10 => 1,
        _ => return 0,
    };
    1
}

#[no_mangle]
pub extern "C" fn sim_trace(_: &Board, op: u32, _: *const u8, out: &mut u32) -> u32 {
    *out = 0;
    u32::from(op == 3) // trace disabled
}

#[no_mangle]
pub unsafe extern "C" fn sim_blob(_: &Board, op: u32, out: *mut u8, max: usize) -> usize {
    let bytes = match op {
        0 => INPUTS,
        1 => OUTPUTS,
        _ => return 0,
    }
    .as_bytes();
    if out.is_null() || max == 0 {
        return bytes.len();
    }
    let count = bytes.len().min(max);
    ptr::copy_nonoverlapping(bytes.as_ptr(), out, count);
    count
}

#[no_mangle]
pub extern "C" fn runner_get_caps(_: &Board, caps: &mut [u32; 4]) -> u32 {
    *caps = [KIND, 0x7f | (1 << CHECKPOINT), 1 << 2, 0x63b];
    1
}

#[no_mangle]
pub unsafe extern "C" fn runner_mem(
    board: &mut Board,
    op: u32,
    space: u32,
    offset: usize,
    ptr: *mut u8,
    len: usize,
    _: u32,
) -> usize {
    if ptr.is_null() || op > 2 || offset.checked_add(len).is_none() {
        return 0;
    }
    let data = slice::from_raw_parts_mut(ptr, len);
    if space == CHECKPOINT {
        return if offset == 0 {
            board.checkpoint(op, data)
        } else {
            0
        };
    }
    let read = op == 1;
    let mut copied = 0;
    while copied < len {
        let address = offset + copied;
        let (region, start) = if space == 0 {
            match gb_address(address & 0xffff) {
                Some((RUNNER_MEM_SPACE_ROM, addr)) if read => {
                    let mut mapper = board.state;
                    data[copied] = mapper.cartridge(&board.rom, addr, false, 0, false);
                    copied += 1;
                    continue;
                }
                Some((RUNNER_MEM_SPACE_ROM, _)) => break,
                Some(pair) => pair,
                None if read => {
                    data[copied] = 0xff;
                    copied += 1;
                    continue;
                }
                None => break,
            }
        } else {
            (space, address)
        };
        let Some(bytes) = board.memory(region, start, read) else {
            break;
        };
        let n = if space == 0 { 1 } else { len - copied }.min(bytes.len());
        if n == 0 {
            break;
        }
        let slice = &mut data[copied..copied + n];
        if read {
            slice.copy_from_slice(&bytes[..n]);
        } else {
            bytes[..n].copy_from_slice(slice);
        }
        copied += n;
    }
    copied
}

#[no_mangle]
pub extern "C" fn runner_run(
    board: &mut Board,
    dots: usize,
    _: u32,
    _: u32,
    mode: u32,
    result: &mut [u32; 5],
) -> u32 {
    let run = board.run(dots, mode == RUN_TO_FRAME);
    *result = [0, 0, run.cycles_run as u32, 0, run.frames_completed];
    1
}

#[no_mangle]
pub extern "C" fn runner_control(board: &mut Board, op: u32, value: u32, _: u32) -> u32 {
    if op == SET_SCHEDULE && SCHEDULE_AVAILABLE && value <= 1 {
        board.plain = value == 0;
        return 1;
    }
    if op != 2 {
        return 0;
    }
    board.lcd.fill(0);
    board.state.lcd = GbLcdState::default();
    board.state.clock_phase = 0;
    1
}

#[no_mangle]
pub extern "C" fn runner_probe(board: &Board, op: u32, arg: usize) -> u32 {
    match op {
        0 => KIND,
        1 => 1,
        3 => LCD_SIZE as u32,
        4 => board.state.lcd.frame_count as u32,
        5 => board.circuit.pins[LY],
        9 => board.circuit.pins.get(arg).copied().unwrap_or(0),
        10 => board.circuit.pins[LCD_ON],
        _ => 0,
    }
}
