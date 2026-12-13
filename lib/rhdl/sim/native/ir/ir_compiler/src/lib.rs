//! IR Compiler - generates specialized Rust code from Behavior IR
//!
//! This is a pure Rust library with C ABI exports. No Ruby dependencies.
//! Ruby bindings are done via Fiddle in the Ruby wrapper class.
//!
//! The module is organized as:
//! - core.rs: Generic IR simulation infrastructure
//! - extensions/: Example-specific extensions
//!   - apple2/: Apple II full system simulation
//!   - gameboy/: Game Boy full system simulation
//!   - mos6502/: MOS6502 CPU standalone simulation
//!   - cpu8bit/: examples/8bit CPU standalone simulation
//! - ffi.rs: Core C ABI function exports

mod core;
#[cfg(feature = "aot")]
include!(concat!(env!("OUT_DIR"), "/aot_module.rs"));
mod extensions;
mod ffi;
#[path = "../../common/runtime_value.rs"]
mod runtime_value;
#[path = "../../common/runtime_frontend.rs"]
mod runtime_frontend;
#[path = "../../common/signal_value.rs"]
mod signal_value;
mod vcd;

pub use core::CoreSimulator;
pub use extensions::{Apple2Extension, Cpu8BitExtension, GameBoyExtension, Mos6502Extension};
pub use vcd::{VcdTracer, TraceMode, SignalChange, TraceStats};

// Re-export FFI functions at crate root for easier linking
pub use ffi::*;
