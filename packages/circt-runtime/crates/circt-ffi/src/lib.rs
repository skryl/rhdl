//! Native bindings for the IR interpreter, JIT and compiler. All symbols come
//! from the same library and each live context keeps that library borrowed.
use circt_plan::{signal_value::SignalValue128, Plan};
use libloading::Library;
use std::{
    ffi::{c_char, c_int, c_uint, c_ulong, c_void, CStr},
    path::Path,
    ptr::{self, NonNull},
};

type Create = unsafe extern "C" fn(*const c_char, usize, c_uint, *mut *mut c_char) -> *mut c_void;
type FreeError = unsafe extern "C" fn(*mut c_char);
type Destroy = unsafe extern "C" fn(*mut c_void);
type Signal = unsafe extern "C" fn(
    *mut c_void,
    c_uint,
    *const c_char,
    c_uint,
    *const SignalValue128,
    *mut SignalValue128,
) -> c_int;
type Exec = unsafe extern "C" fn(
    *mut c_void,
    c_uint,
    c_ulong,
    c_ulong,
    *mut c_ulong,
    *mut *mut c_char,
) -> c_int;

const PEEK: c_uint = 2;
const POKE: c_uint = 3;

#[derive(Debug, Copy, Clone)]
#[repr(u32)]
pub enum Operation {
    Evaluate = 0,
    Tick = 1,
    Reset = 5,
    Compile = 9,
}

pub struct Backend {
    create: Create,
    destroy: Destroy,
    free_error: FreeError,
    signal: Signal,
    exec: Exec,
    _library: Library,
}

impl Backend {
    /// Load a trusted simulator. Missing symbols are reported before creation.
    ///
    /// # Safety
    /// The library, including its initializers, must be trusted and provide
    /// the IR simulator C ABI. Each call to sim_create must own its data after
    /// returning and any error string must be released with sim_free_error.
    pub unsafe fn load(path: impl AsRef<Path>) -> Result<Self, libloading::Error> {
        let library = unsafe { Library::new(path.as_ref())? };
        // SAFETY: the caller guarantees the ABI, and the handle is stored
        // alongside the function pointers until every context has dropped.
        unsafe {
            Ok(Self {
                signal: *library.get(b"sim_signal_wide")?,
                create: *library.get(b"sim_create")?,
                destroy: *library.get(b"sim_destroy")?,
                free_error: *library.get(b"sim_free_error")?,
                exec: *library.get(b"sim_exec")?,
                _library: library,
            })
        }
    }

    pub fn create(&self, plan: &Plan<'_>, sub_cycles: u32) -> Result<Context<'_>, String> {
        let bytes = plan.bytes();
        let mut error = ptr::null_mut();
        // SAFETY: the validated bytes outlive the call and the error pointer
        // refers to a local slot that will be consumed immediately.
        let ctx =
            unsafe { (self.create)(bytes.as_ptr().cast(), bytes.len(), sub_cycles, &mut error) };
        let message = unsafe { self.take_error(error) };
        let ctx = NonNull::new(ctx)
            .ok_or_else(|| message.unwrap_or_else(|| "Cannot create simulator".into()))?;
        Ok(Context { ctx, backend: self })
    }

    // SAFETY: error must be null or a fresh error from this backend.
    unsafe fn take_error(&self, error: *mut c_char) -> Option<String> {
        if error.is_null() {
            return None;
        }
        let message = unsafe { CStr::from_ptr(error) }
            .to_string_lossy()
            .into_owned();
        unsafe { (self.free_error)(error) };
        Some(message)
    }
}

/// An exclusively owned simulator. Its backend is borrowed until destruction.
pub struct Context<'backend> {
    backend: &'backend Backend,
    ctx: NonNull<c_void>,
}

impl Drop for Context<'_> {
    fn drop(&mut self) {
        // SAFETY: only create can construct a Context and the pointer is
        // never shared or transferred out of it.
        unsafe { (self.backend.destroy)(self.ctx.as_ptr()) }
    }
}

impl Context<'_> {
    pub fn poke(&mut self, name: &CStr, value: u128) -> Result<(), String> {
        let value = SignalValue128::from_value(value);
        // SAFETY: the context is exclusively borrowed, the name and value
        // remain valid throughout, and POKE does not require an output.
        match unsafe {
            (self.backend.signal)(
                self.ctx.as_ptr(),
                POKE,
                name.as_ptr(),
                0,
                &value,
                ptr::null_mut(),
            )
        } {
            1 => Ok(()),
            _ => Err(format!("Cannot write {name:?}")),
        }
    }

    pub fn peek(&mut self, name: &CStr) -> Result<u128, String> {
        let mut out = SignalValue128::default();
        // SAFETY: PEEK receives a valid output slot and ignores its input.
        match unsafe {
            (self.backend.signal)(
                self.ctx.as_ptr(),
                PEEK,
                name.as_ptr(),
                0,
                ptr::null(),
                &mut out,
            )
        } {
            1 => Ok(out.to_value()),
            _ => Err(format!("Cannot read {name:?}")),
        }
    }

    pub fn execute(&mut self, operation: Operation) -> Result<(), String> {
        let mut out = 0;
        let mut error = ptr::null_mut();
        // SAFETY: none of the supported operations require additional
        // arguments, and both out parameters point to local storage.
        let ok = unsafe {
            (self.backend.exec)(
                self.ctx.as_ptr(),
                operation as c_uint,
                0,
                0,
                &mut out,
                &mut error,
            )
        };
        let message = unsafe { self.backend.take_error(error) };
        match ok {
            1 => Ok(()),
            _ => Err(message.unwrap_or_else(|| format!("Backend rejected {operation:?}"))),
        }
    }
}
