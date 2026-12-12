//! Common Ruby Fiddle ABI for all gate-level evaluators.
use super::{Evaluator, Simulator};
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int};
use std::{ptr, slice};

pub struct NetlistSimContext {
    sim: Simulator,
}

const SIM_EXEC_EVALUATE: c_int = 0;
const SIM_EXEC_TICK: c_int = 1;
const SIM_EXEC_RUN_TICKS: c_int = 2;
const SIM_EXEC_RESET: c_int = 3;
const SIM_EXEC_COMPILE: c_int = 4;
const SIM_EXEC_IS_COMPILED: c_int = 5;

const SIM_QUERY_NET_COUNT: c_int = 0;
const SIM_QUERY_GATE_COUNT: c_int = 1;
const SIM_QUERY_DFF_COUNT: c_int = 2;
const SIM_QUERY_LANES: c_int = 3;

const SIM_BLOB_INPUT_NAMES: c_int = 0;
const SIM_BLOB_OUTPUT_NAMES: c_int = 1;
const SIM_BLOB_GENERATED_CODE: c_int = 2;
const SIM_BLOB_SIMD_MODE: c_int = 3;

fn set_error(error_out: *mut *mut c_char, msg: String) {
    if error_out.is_null() {
        return;
    }
    let cstr = CString::new(msg).unwrap_or_else(|_| CString::new("error").unwrap());
    unsafe {
        *error_out = cstr.into_raw();
    }
}

fn clear_error(error_out: *mut *mut c_char) {
    if error_out.is_null() {
        return;
    }
    unsafe {
        *error_out = ptr::null_mut();
    }
}

unsafe fn read_cstr(ptr: *const c_char) -> Result<String, String> {
    if ptr.is_null() {
        return Err("null pointer".to_string());
    }
    let s = CStr::from_ptr(ptr)
        .to_str()
        .map_err(|e| format!("invalid UTF-8: {}", e))?;
    Ok(s.to_string())
}

#[no_mangle]
pub unsafe extern "C" fn sim_create(
    json: *const c_char,
    config: *const c_char,
    error_out: *mut *mut c_char,
) -> *mut NetlistSimContext {
    clear_error(error_out);

    let json = match read_cstr(json) {
        Ok(v) => v,
        Err(e) => {
            set_error(error_out, format!("invalid JSON input: {}", e));
            return ptr::null_mut();
        }
    };

    let config = read_cstr(config).unwrap_or_default();
    match Simulator::new(&json, &config) {
        Ok(sim) => Box::into_raw(Box::new(NetlistSimContext { sim })),
        Err(e) => {
            set_error(error_out, e);
            ptr::null_mut()
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_destroy(ctx: *mut NetlistSimContext) {
    if !ctx.is_null() {
        drop(Box::from_raw(ctx));
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_free_error(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_poke_scalar(
    ctx: *mut NetlistSimContext,
    name: *const c_char,
    value: u64,
    error_out: *mut *mut c_char,
) -> c_int {
    clear_error(error_out);
    if ctx.is_null() {
        set_error(error_out, "simulator context is null".to_string());
        return 0;
    }

    let name = match read_cstr(name) {
        Ok(v) => v,
        Err(e) => {
            set_error(error_out, format!("invalid signal name: {}", e));
            return 0;
        }
    };

    match (*ctx).sim.poke(&name, value) {
        Ok(()) => 1,
        Err(e) => {
            set_error(error_out, e);
            0
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_poke_bus(
    ctx: *mut NetlistSimContext,
    name: *const c_char,
    values: *const u64,
    len: usize,
    error_out: *mut *mut c_char,
) -> c_int {
    clear_error(error_out);
    if ctx.is_null() {
        set_error(error_out, "simulator context is null".to_string());
        return 0;
    }
    if values.is_null() && len > 0 {
        set_error(error_out, "values pointer is null".to_string());
        return 0;
    }

    let name = match read_cstr(name) {
        Ok(v) => v,
        Err(e) => {
            set_error(error_out, format!("invalid signal name: {}", e));
            return 0;
        }
    };

    let vals = slice::from_raw_parts(values, len);
    match (*ctx).sim.poke_bus(&name, vals) {
        Ok(()) => 1,
        Err(e) => {
            set_error(error_out, e);
            0
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_peek_bus(
    ctx: *mut NetlistSimContext,
    name: *const c_char,
    out_values: *mut u64,
    out_capacity: usize,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> c_int {
    clear_error(error_out);

    if ctx.is_null() {
        set_error(error_out, "simulator context is null".to_string());
        return 0;
    }
    if out_len.is_null() {
        set_error(error_out, "out_len pointer is null".to_string());
        return 0;
    }

    let name = match read_cstr(name) {
        Ok(v) => v,
        Err(e) => {
            set_error(error_out, format!("invalid signal name: {}", e));
            return 0;
        }
    };

    match (*ctx).sim.peek_bus(&name) {
        Ok(values) => {
            *out_len = values.len();
            if out_values.is_null() || out_capacity == 0 {
                return 1;
            }
            if out_capacity < values.len() {
                set_error(
                    error_out,
                    format!(
                        "output buffer too small: need {}, got {}",
                        values.len(),
                        out_capacity
                    ),
                );
                return 0;
            }
            if !values.is_empty() {
                ptr::copy_nonoverlapping(values.as_ptr(), out_values, values.len());
            }
            1
        }
        Err(e) => {
            set_error(error_out, e);
            0
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_exec(
    ctx: *mut NetlistSimContext,
    op: c_int,
    arg: usize,
    error_out: *mut *mut c_char,
) -> c_int {
    clear_error(error_out);

    if ctx.is_null() {
        set_error(error_out, "simulator context is null".to_string());
        return 0;
    }

    match op {
        SIM_EXEC_EVALUATE => {
            (*ctx).sim.evaluate();
            1
        }
        SIM_EXEC_TICK => {
            (*ctx).sim.tick();
            1
        }
        SIM_EXEC_RUN_TICKS => {
            (*ctx).sim.run_ticks(arg);
            1
        }
        SIM_EXEC_RESET => {
            (*ctx).sim.reset();
            1
        }
        SIM_EXEC_COMPILE => match (*ctx).sim.backend.compile() {
            Ok(()) => 1,
            Err(e) => {
                set_error(error_out, e);
                0
            }
        },
        SIM_EXEC_IS_COMPILED => {
            if (*ctx).sim.backend.compiled() {
                1
            } else {
                0
            }
        }
        _ => {
            set_error(error_out, format!("unknown exec op: {}", op));
            0
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_query(ctx: *const NetlistSimContext, op: c_int) -> usize {
    if ctx.is_null() {
        return 0;
    }
    match op {
        SIM_QUERY_NET_COUNT => (*ctx).sim.net_count,
        SIM_QUERY_GATE_COUNT => (*ctx).sim.gate_count,
        SIM_QUERY_DFF_COUNT => (*ctx).sim.dffs.len(),
        SIM_QUERY_LANES => (*ctx).sim.lanes,
        _ => 0,
    }
}

#[no_mangle]
pub unsafe extern "C" fn sim_blob(
    ctx: *const NetlistSimContext,
    op: c_int,
    out_buf: *mut u8,
    out_len: usize,
) -> usize {
    if ctx.is_null() {
        return 0;
    }

    let data = match op {
        SIM_BLOB_INPUT_NAMES => (*ctx).sim.input_names_csv(),
        SIM_BLOB_OUTPUT_NAMES => (*ctx).sim.output_names_csv(),
        SIM_BLOB_GENERATED_CODE => (*ctx).sim.backend.generated_code().to_owned(),
        SIM_BLOB_SIMD_MODE => (*ctx).sim.backend.mode().to_string(),
        _ => String::new(),
    };

    let bytes = data.as_bytes();
    if out_buf.is_null() || out_len == 0 {
        return bytes.len();
    }

    let n = bytes.len().min(out_len);
    ptr::copy_nonoverlapping(bytes.as_ptr(), out_buf, n);
    n
}
