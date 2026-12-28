//! Select one implementation at build time. Each evaluator exports
//! the same C symbol names, so they must remain separate libraries.
#[cfg(all(feature = "jit", feature = "compiler"))]
compile_error!("Build the gates JIT and compiler as separate dynamic libraries");

#[cfg(not(any(feature = "jit", feature = "compiler")))]
#[path = "../../../netlist/netlist_interpreter/src/lib.rs"]
mod interpreter;

#[cfg(feature = "compiler")]
#[path = "../../../netlist/netlist_compiler/src/lib.rs"]
mod compiler;

#[cfg(feature = "jit")]
#[path = "../../../netlist/netlist_jit/src/lib.rs"]
mod jit;

#[cfg(test)]
mod tests;
