use std::{env, fs, path::PathBuf};

fn main() {
    println!("cargo:rerun-if-env-changed=RHDL_AOT_SOURCE");
    if env::var_os("CARGO_FEATURE_AOT").is_none() {
        return;
    }

    // Keep the default cargo run --bin aot_codegen workflow. The web and
    // benchmark builders supply isolated sources without editing src/.
    let root = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
    let source =
        root.join(env::var_os("RHDL_AOT_SOURCE").unwrap_or_else(|| "src/aot_generated.rs".into()));
    println!("cargo:rerun-if-changed={}", source.display());
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("aot_module.rs");
    fs::write(out, format!("#[path = {source:?}] mod aot_generated;")).unwrap();
}
