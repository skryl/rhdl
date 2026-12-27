use crate::core::CoreSimulator;

#[path = "../../../../common/riscv.rs"]
mod runner;
pub use runner::RiscvExtension;

const DEFAULT_INST_MEM_BYTES: usize = 128 * 1024 * 1024;

fn core_ready(core: &CoreSimulator) -> bool {
    core.compiled
}
