//! Select a host-built executable plan or the explicit v1 compatibility format.
//! Hardware assembly and MLIR bytecode are inputs to the pinned host compiler.
#[path = "runtime_json.rs"]
mod runtime_json;
#[path = "runtime_model.rs"]
pub mod model;

pub fn load_module(payload: &[u8]) -> Result<model::ModuleIR, String> {
    if payload.starts_with(b"RHDP") {
        return model::ModuleIR::from_plan(payload);
    }
    match payload.iter().find(|byte| !byte.is_ascii_whitespace()) {
        Some(b'{' | b'[') => runtime_json::decode(payload),
        _ => Err("Expected an RHDP plan or legacy JSON. Please compile MLIR on the host first.".into()),
    }
}

#[cfg(test)]
mod input_tests {
    use super::load_module;

    #[test]
    fn assembly_requires_the_pinned_host_compiler() {
        let mlir = b"hw.module @pass(in %x: i8, out q: i8) {\n  hw.output %x : i8\n}";
        assert!(matches!(load_module(mlir), Err(e) if e.contains("compile MLIR")));
    }
}
