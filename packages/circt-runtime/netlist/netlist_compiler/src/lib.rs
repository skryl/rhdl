//! Specialize the combinational schedule with stable rustc. Clock, storage,
//! bit packing and the Fiddle ABI are shared with the other netlist backends.
#[path = "../../common/mod.rs"]
mod common;

use common::{Evaluator, GateType, NetlistIR};
use libloading::Library;
use std::fmt::Write;
use std::fs;
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};

type EvaluateFn = unsafe extern "C" fn(*mut u64, u64);

struct Backend {
    mode: &'static str,
    words: usize,
    source: String,
    // The function pointer is only valid while its library is loaded.
    compiled: Option<(Library, EvaluateFn)>,
}

impl Backend {
    fn generate(ir: &NetlistIR, words: usize) -> String {
        // Keep LLVM's optimization units bounded, including on large CPUs.
        // Fixed-size word arrays let it vectorize independent lanes on stable.
        let mut source = format!("type Net = [u64; {words}];\n");
        let mut calls = String::new();
        for (i, block) in ir.schedule.chunks(128).enumerate() {
            writeln!(
                source,
                "#[inline(never)] unsafe fn block_{i}(n: *mut Net, mask: u64) {{"
            )
            .unwrap();
            writeln!(calls, "block_{i}(n, mask);").unwrap();
            for &idx in block {
                let gate = &ir.gates[idx];
                // All offsets and operand counts are validated before generation.
                let input = |j: usize| format!("(*n.add({}))[k]", gate.inputs[j]);
                let expr = match gate.gate_type {
                    GateType::Const => if gate.value.unwrap_or(0) == 0 {
                        "0"
                    } else {
                        "mask"
                    }
                    .to_owned(),
                    GateType::Buf => input(0),
                    GateType::And => format!("{} & {}", input(0), input(1)),
                    GateType::Or => format!("{} | {}", input(0), input(1)),
                    GateType::Xor => format!("{} ^ {}", input(0), input(1)),
                    GateType::Not => format!("!{} & mask", input(0)),
                    GateType::Mux => {
                        format!("({0} & !{2}) | ({1} & {2})", input(0), input(1), input(2))
                    }
                };
                writeln!(
                    source,
                    "for k in 0..{words} {{ (*n.add({}))[k] = {expr}; }}",
                    gate.output
                )
                .unwrap();
            }
            source.push_str("}\n");
        }
        writeln!(source, "#[no_mangle] pub unsafe extern \"C\" fn evaluate(n: *mut u64, mask: u64) {{\nlet n = n.cast::<Net>();\n{calls}}}").unwrap();
        source
    }

    fn build(&self, dir: &std::path::Path) -> Result<(Library, EvaluateFn), String> {
        let src = dir.join("netlist.rs");
        let lib = dir.join(format!("libnetlist{}", std::env::consts::DLL_SUFFIX));
        fs::write(&src, &self.source).map_err(|e| e.to_string())?;
        let mut cmd = Command::new("rustc");
        cmd.args([
            "--edition=2021",
            "--crate-type=cdylib",
            "-Copt-level=2",
            "-Cpanic=abort",
            "-Aunused",
        ]);
        if self.words > 1 {
            cmd.arg("-Ctarget-cpu=native");
        }
        let output = cmd
            .arg(&src)
            .arg("-o")
            .arg(&lib)
            .output()
            .map_err(|e| format!("Failed to run rustc: {e}"))?;
        if !output.status.success() {
            return Err(format!(
                "Failed to compile netlist: {}",
                String::from_utf8_lossy(&output.stderr)
            ));
        }
        unsafe {
            let library = Library::new(&lib).map_err(|e| e.to_string())?;
            let eval = *library
                .get::<EvaluateFn>(b"evaluate")
                .map_err(|e| e.to_string())?;
            Ok((library, eval))
        }
    }
}

impl Evaluator for Backend {
    fn new(ir: &NetlistIR, config: &str) -> Result<Self, String> {
        #[cfg(target_arch = "x86_64")]
        let (avx2, avx512) = (
            is_x86_feature_detected!("avx2"),
            is_x86_feature_detected!("avx512f"),
        );
        #[cfg(not(target_arch = "x86_64"))]
        let (avx2, avx512) = (false, false);
        let (mode, words) = match config {
            "avx512" | "512" if avx512 => ("avx512", 8),
            "avx2" | "256" if avx2 => ("avx2", 4),
            "scalar" | "64" => ("scalar", 1),
            "auto" | "" if avx512 => ("avx512", 8),
            "auto" | "" if avx2 => ("avx2", 4),
            "auto" | "" => ("scalar", 1),
            _ => return Err(format!("Unsupported SIMD mode on this host: {config}")),
        };
        Ok(Self {
            mode,
            words,
            source: Self::generate(ir, words),
            compiled: None,
        })
    }

    fn words(&self) -> usize {
        self.words
    }
    fn mode(&self) -> &'static str {
        self.mode
    }
    fn compiled(&self) -> bool {
        self.compiled.is_some()
    }
    fn generated_code(&self) -> &str {
        &self.source
    }

    fn compile(&mut self) -> Result<(), String> {
        if self.compiled() {
            return Ok(());
        }
        static NEXT_ID: AtomicUsize = AtomicUsize::new(0);
        let dir = loop {
            let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
            let path =
                std::env::temp_dir().join(format!("rhdl-netlist-{}-{id}", std::process::id()));
            match fs::create_dir(&path) {
                Ok(()) => break path,
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e.to_string()),
            }
        };
        let result = self.build(&dir);
        let _ = fs::remove_dir_all(&dir);
        self.compiled = Some(result?);
        Ok(())
    }

    fn evaluate(&self, nets: &mut [u64], mask: u64) {
        if let Some((_, eval)) = &self.compiled {
            // One array of self.words u64s per validated net.
            unsafe { eval(nets.as_mut_ptr(), mask) }
        }
    }
}
