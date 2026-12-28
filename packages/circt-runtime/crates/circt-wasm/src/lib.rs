//! Link the interpreter's existing C interface into a standalone Wasm module.
//! Keep the names used by the browser and the native adapters in sync. The
//! export contract is exercised against a real module in test/wasm.mjs.
pub use ir_interpreter::{
    ir_sim_get_memory_idx, ir_sim_mem_write_bytes, runner_control, runner_get_caps, runner_mem,
    runner_probe, runner_run, sim_blob, sim_create, sim_destroy, sim_exec, sim_free_error,
    sim_get_caps, sim_peek_word_by_idx, sim_peek_word_by_name, sim_poke_word_by_idx,
    sim_poke_word_by_name, sim_signal, sim_signal_wide, sim_trace, sim_wasm_alloc,
    sim_wasm_dealloc,
};
