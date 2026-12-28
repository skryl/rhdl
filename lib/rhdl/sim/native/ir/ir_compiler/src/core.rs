//! Core IR Compiler - generates specialized Rust code from Behavior IR
//!
//! This module contains the generic IR simulation infrastructure without
//! any example-specific code (Apple II, MOS6502, etc.)

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
#[cfg(not(feature = "aot"))]
use std::fs;
#[cfg(not(feature = "aot"))]
use std::process::Command;
#[cfg(not(feature = "aot"))]
use std::time::{SystemTime, UNIX_EPOCH};

use crate::runtime_frontend::load_module;
pub use crate::runtime_frontend::model::*;

use crate::runtime_value::RuntimeValue;
use crate::signal_value::{
    compute_mask as wide_mask,
    SignalValue,
};

#[cfg(feature = "aot")]
type CompiledLibrary = ();
#[cfg(not(feature = "aot"))]
type CompiledLibrary = libloading::Library;
#[cfg(not(feature = "aot"))]
type CompiledEvalFn = unsafe extern "C" fn(*mut SignalValue, *const u64, *const *const u64, usize);
pub(crate) type CompiledSampleFn =
    unsafe extern "C" fn(*mut SignalValue, *const u64, *const *const u64, *mut SignalValue);
pub(crate) type CompiledTickFn = unsafe extern "C" fn(*mut SignalValue, usize, *mut SignalValue, *mut SignalValue, bool);

const CHUNKED_EVALUATE_ASSIGN_THRESHOLD: usize = 256;
// Retain shared expression temporaries across nearby plan assignments without
// handing the optimizer a single unbounded function on processor designs.
const CHUNKED_EVALUATE_ASSIGNS_PER_FN: usize = 48;
const LARGE_NON_TICK_CHUNKED_EVALUATE_ASSIGN_THRESHOLD: usize = 8_192;
const LARGE_NON_TICK_CHUNKED_EVALUATE_ASSIGNS_PER_FN: usize = 1_024;
const SCHEDULED_SAMPLES_PER_FN: usize = 256;
const LARGE_RUSTC_SOURCE_BYTES_THRESHOLD: usize = 8 * 1024 * 1024;
const RUNTIME_RUSTC_OPT_LEVEL: &str = "2";
const RUNTIME_RUSTC_CODEGEN_UNITS: &str = "64";
// Large netlists execute many generated mask, shift and array accesses.
// Level 1 folds these without the cost of full optimization on huge units.
const LARGE_RUNTIME_RUSTC_OPT_LEVEL: &str = "1";
const LARGE_RUNTIME_RUSTC_CODEGEN_UNITS: &str = "256";
const RUNTIME_RUSTC_TARGET_CPU: &str = "native";
const COMPILED_WIDE_SIGNAL_WORDS: usize = 2;
const LARGE_NARROW_CONCAT_PART_THRESHOLD: usize = 16;
const SINGLE_USE_EXPR_MATERIALIZE_COMPLEXITY_THRESHOLD: u32 = 131_072;
const SINGLE_USE_EXPR_MATERIALIZE_COMPLEXITY_THRESHOLD_BIT1: u32 = 8_192;
const SINGLE_USE_EXPR_MATERIALIZE_MAX_WIDTH: usize = 8;

#[derive(Default)]
struct ExprCodegenState {
    emitted: HashSet<usize>,
    emitting: HashSet<usize>,
    temp_counter: usize,
    wide_expr_ref_temps: HashMap<usize, String>,
    wide_signal_temps: HashMap<usize, String>,
    wide_slice_temps: HashMap<(usize, usize, usize), String>,
}

impl ExprCodegenState {
    fn fresh_temp(&mut self, prefix: &str) -> String {
        let name = format!("{}_{}", prefix, self.temp_counter);
        self.temp_counter += 1;
        name
    }

    fn cached_wide_signal_load(
        &mut self,
        idx: usize,
        signals_ptr: &str,
        wide_words_ptr: &str,
        emitted_lines: &mut Vec<String>,
    ) -> String {
        if let Some(name) = self.wide_signal_temps.get(&idx) {
            return name.clone();
        }

        let name = self.fresh_temp("wide_signal");
        emitted_lines.push(format!(
            "let {} = wide_load_signal({}, {}, {});",
            name, signals_ptr, wide_words_ptr, idx
        ));
        self.wide_signal_temps.insert(idx, name.clone());
        name
    }

    fn cached_wide_signal_slice(
        &mut self,
        idx: usize,
        low: usize,
        width: usize,
        signals_ptr: &str,
        wide_words_ptr: &str,
        emitted_lines: &mut Vec<String>,
    ) -> String {
        let key = (idx, low, width);
        if let Some(name) = self.wide_slice_temps.get(&key) {
            return name.clone();
        }

        let base = self.cached_wide_signal_load(idx, signals_ptr, wide_words_ptr, emitted_lines);
        let name = self.fresh_temp("wide_slice");
        emitted_lines.push(format!(
            "let {} = wide_slice_u128({}, {}, {});",
            name, base, low, width
        ));
        self.wide_slice_temps.insert(key, name.clone());
        name
    }
}

// ============================================================================
// Core Simulator State
// ============================================================================

/// Core IR simulator - generic circuit simulation without example-specific features
pub struct CoreSimulator {
    /// IR definition
    pub ir: ModuleIR,
    /// Signal values (Vec for O(1) access)
    pub signals: Vec<SignalValue>,
    /// Overwide signal words above bit 127, little-endian 64-bit limbs.
    pub wide_signal_words: Vec<Vec<u64>>,
    /// Fixed transport view for compiled evaluate (bits 128..255).
    pub compiled_wide_signal_words: Vec<[u64; COMPILED_WIDE_SIGNAL_WORDS]>,
    // Only 129..=256-bit signals use the separate fixed-size high words.
    // Larger values already point directly to wide_signal_words.
    compiled_wide_indices: Vec<usize>,
    /// Stable pointers to signal high-word storage for signals wider than 256 bits.
    pub compiled_overwide_signal_ptrs: Vec<*const u64>,
    /// Signal widths
    pub widths: Vec<usize>,
    /// Signal name to index mapping
    pub name_to_idx: HashMap<String, usize>,
    /// Direct incoming reference count for each compact expr id
    pub expr_ref_use_counts: Vec<usize>,
    /// Approximate compact expr complexity, capped for selective materialization.
    pub expr_ref_complexities: Vec<u32>,
    /// Per-root memoization for compact expr evaluation on the runtime-only path.
    runtime_expr_cache: RefCell<RuntimeExprEvalCache>,
    /// Input names
    pub input_names: Vec<String>,
    /// Output names
    pub output_names: Vec<String>,
    /// Reset values for registers (signal index -> reset value)
    pub reset_values: Vec<(usize, RuntimeValue)>,
    /// Topologically sorted combinational assignments for full runtime fallback
    pub comb_assigns: Vec<(usize, usize)>,
    /// Topologically sorted combinational assignments that still require
    /// runtime evaluation even when the core is compiled.
    pub runtime_comb_assigns: Vec<(usize, usize)>,
    /// Topologically sorted combinational assignment indices that are safe to
    /// lower into generated Rust.
    pub compiled_comb_assign_indices: Vec<usize>,
    /// Next register values buffer
    pub next_regs: Vec<SignalValue>,
    /// Overwide next-register words above bit 127, little-endian 64-bit limbs.
    pub wide_next_reg_words: Vec<Vec<u64>>,
    /// Sequential assignment expressions
    pub seq_exprs: Vec<(usize, usize)>,
    /// Sequential assignment target indices
    pub seq_targets: Vec<usize>,
    /// Clock signal index for each sequential assignment
    pub seq_clocks: Vec<usize>,
    /// All unique clock signal indices
    pub clock_indices: Vec<usize>,
    direct_clock: Vec<usize>,
    async_resets: Vec<AsyncReset>,
    /// Old clock values for edge detection
    pub prev_clock_values: Vec<SignalValue>,
    /// Pre-grouped: for each clock domain, list of (seq_assign_idx, target_idx)
    pub clock_domain_assigns: Vec<Vec<(usize, usize)>>,
    tick_rising_clocks: Vec<bool>,
    /// A simulator owns one buffer. The signal prefix is followed by one
    /// range per memory, shared by compiled expressions and runtime fallback.
    memory_ranges: Vec<std::ops::Range<usize>>,
    /// Overwide memory words above bit 127, little-endian 64-bit limbs.
    pub wide_memory_words: Vec<Vec<Vec<u64>>>,
    /// Memory name to index
    pub memory_name_to_idx: HashMap<String, usize>,
    /// Compiled library (if compilation succeeded)
    pub compiled_lib: Option<CompiledLibrary>,
    #[cfg(not(feature = "aot"))]
    /// Cached compiled evaluate entry point
    pub compiled_eval_fn: Option<CompiledEvalFn>,
    #[cfg(not(feature = "aot"))]
    /// Cached compiled tick entry point when generated tick helpers are available
    pub compiled_tick_fn: Option<CompiledTickFn>,
    // A model with wide state still has many scalar register inputs that
    // the expression compiler can evaluate. Keep the shared clock scheduler.
    compiled_sample_fn: Option<CompiledSampleFn>,
    compiled_samples: Vec<bool>,
    /// Whether compilation succeeded
    pub compiled: bool,
    /// Design contains over-128-bit state that the generated tick-helper path
    /// cannot yet compile directly.
    pub has_overwide_tick_helper_state: bool,
}

include!("../../common/runtime_clock.rs");
include!("../../common/runtime_eval.rs");

impl CoreSimulator {
    fn rustc_profile_for_generated_code(code: &str) -> (&'static str, &'static str, &'static str) {
        if code.len() > LARGE_RUSTC_SOURCE_BYTES_THRESHOLD {
            (
                LARGE_RUNTIME_RUSTC_OPT_LEVEL,
                LARGE_RUNTIME_RUSTC_CODEGEN_UNITS,
                RUNTIME_RUSTC_TARGET_CPU,
            )
        } else {
            (
                RUNTIME_RUSTC_OPT_LEVEL,
                RUNTIME_RUSTC_CODEGEN_UNITS,
                RUNTIME_RUSTC_TARGET_CPU,
            )
        }
    }

    fn resolve_signal_indices_in_ir(ir: &mut ModuleIR, name_to_idx: &HashMap<String, usize>) {
        for expr in &mut ir.exprs {
            Self::resolve_signal_indices_in_expr(expr, name_to_idx);
        }
        for assign in &mut ir.assigns {
            Self::resolve_signal_indices_in_expr(&mut assign.expr, name_to_idx);
        }
        for process in &mut ir.processes {
            for stmt in &mut process.statements {
                Self::resolve_signal_indices_in_expr(&mut stmt.expr, name_to_idx);
            }
        }
        for port in &mut ir.write_ports {
            Self::resolve_signal_indices_in_expr(&mut port.addr, name_to_idx);
            Self::resolve_signal_indices_in_expr(&mut port.data, name_to_idx);
            Self::resolve_signal_indices_in_expr(&mut port.enable, name_to_idx);
        }
    }

    fn resolve_signal_indices_in_expr(expr: &mut ExprDef, name_to_idx: &HashMap<String, usize>) {
        match expr {
            ExprDef::Signal { name, width } => {
                if let Some(&idx) = name_to_idx.get(name) {
                    *expr = ExprDef::SignalIndex { idx, width: *width };
                }
            }
            ExprDef::SignalIndex { .. } | ExprDef::Literal { .. } | ExprDef::ExprRef { .. } => {}
            ExprDef::UnaryOp { operand, .. } => {
                Self::resolve_signal_indices_in_expr(operand, name_to_idx);
            }
            ExprDef::BinaryOp { left, right, .. } => {
                Self::resolve_signal_indices_in_expr(left, name_to_idx);
                Self::resolve_signal_indices_in_expr(right, name_to_idx);
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => {
                Self::resolve_signal_indices_in_expr(condition, name_to_idx);
                Self::resolve_signal_indices_in_expr(when_true, name_to_idx);
                Self::resolve_signal_indices_in_expr(when_false, name_to_idx);
            }
            ExprDef::Slice { base, .. } => {
                Self::resolve_signal_indices_in_expr(base, name_to_idx);
            }
            ExprDef::Concat { parts, .. } => {
                for part in parts {
                    Self::resolve_signal_indices_in_expr(part, name_to_idx);
                }
            }
            ExprDef::Resize { expr, .. } => {
                Self::resolve_signal_indices_in_expr(expr, name_to_idx);
            }
            ExprDef::MemRead { addr, .. } => {
                Self::resolve_signal_indices_in_expr(addr, name_to_idx);
            }
        }
    }

    pub fn design_id(json: &str) -> u64 {
        Self::model_id(json.as_bytes())
    }

    pub fn model_id(payload: &[u8]) -> u64 {
        use std::hash::{DefaultHasher, Hasher};
        // Hash bytes directly so the host and wasm32 agree on lengths.
        let mut hash = DefaultHasher::new();
        if payload.starts_with(b"RHDP") {
            hash.write(payload);
        } else {
            hash.write(payload.trim_ascii());
        }
        hash.finish()
    }

    pub fn new(json: &str) -> Result<Self, String> {
        Self::from_bytes(json.as_bytes())
    }

    pub fn from_bytes(payload: &[u8]) -> Result<Self, String> {
        // AOT code indexes fixed buffers for one specific design.
        #[cfg(feature = "aot")]
        if Self::model_id(payload) != crate::aot_generated::DESIGN_ID {
            return Err("AOT simulator does not match the supplied design. Rebuild the artifact or use the interpreter.".into());
        }
        let mut ir: ModuleIR = load_module(payload)?;
        let expr_count = ir.exprs.len();

        let mut signals = Vec::new();
        let mut widths = Vec::new();
        let mut name_to_idx = HashMap::new();
        let mut input_names = Vec::new();
        let mut output_names = Vec::new();

        // Build signal table - ports first
        for port in &ir.ports {
            let idx = signals.len();
            signals.push(0u128);
            widths.push(port.width);
            name_to_idx.insert(port.name.clone(), idx);
            match port.direction {
                Direction::In => input_names.push(port.name.clone()),
                Direction::Out => output_names.push(port.name.clone()),
            }
        }

        // Then nets
        for net in &ir.nets {
            let idx = signals.len();
            signals.push(0u128);
            widths.push(net.width);
            name_to_idx.insert(net.name.clone(), idx);
        }

        // Then regs (with optional reset values)
        // Initialize signals with reset values directly (like monolithic version)
        let mut reset_values = Vec::new();
        for reg in &ir.regs {
            let idx = signals.len();
            let reset_val = reg.startup_value();
            signals.push(reset_val.low_u128());
            widths.push(reg.width);
            name_to_idx.insert(reg.name.clone(), idx);
            if !reset_val.is_zero() {
                reset_values.push((idx, reset_val));
            }
        }

        // Build sequential assignment info
        let mut seq_exprs = Vec::new();
        let mut seq_targets = Vec::new();
        let mut seq_clocks = Vec::new();
        let mut clock_indices_set = HashSet::new();

        for (process_idx, process) in ir.processes.iter().enumerate() {
            if !process.clocked {
                continue;
            }
            let clk_name = process.clock.as_deref().unwrap_or("clk");
            let clk_idx = *name_to_idx.get(clk_name).unwrap_or(&0);
            clock_indices_set.insert(clk_idx);

            for (stmt_idx, stmt) in process.statements.iter().enumerate() {
                if let Some(&idx) = name_to_idx.get(&stmt.target) {
                    seq_exprs.push((process_idx, stmt_idx));
                    seq_targets.push(idx);
                    seq_clocks.push(clk_idx);
                }
            }
        }

        // Sort clock indices for deterministic ordering (HashSet iteration order is undefined)
        // Memory-only clocks also need edge history.
        for port in &ir.write_ports {
            let index = name_to_idx.get(&port.clock)
                .ok_or_else(|| format!("Unknown memory clock {}", port.clock))?;
            clock_indices_set.insert(*index);
        }
        let mut clock_indices: Vec<usize> = clock_indices_set.into_iter().collect();
        clock_indices.sort();
        let direct_clock = ir.direct_clock_tree("clk", &name_to_idx, &clock_indices);
        let async_resets = ir.async_resets(&name_to_idx, &widths)?;
        let clock_index_to_slot: HashMap<usize, usize> = clock_indices
            .iter()
            .enumerate()
            .map(|(slot, &clk_idx)| (clk_idx, slot))
            .collect();
        // The generated tick ABI uses fixed arrays, including a single
        // scratch element for a design without clocks or registers.
        let clock_domain_count = clock_indices.len();
        let prev_clock_values = vec![0u128; clock_domain_count.max(1)];
        let next_regs = vec![0u128; seq_targets.len().max(1)];
        let wide_next_reg_words = seq_targets
            .iter()
            .map(|&target_idx| {
                let width = widths.get(target_idx).copied().unwrap_or(0);
                if width > 128 {
                    RuntimeValue::zero(width).high_words(width)
                } else {
                    Vec::new()
                }
            })
            .collect();
        let seq_clock_slots: Vec<usize> = seq_clocks
            .iter()
            .map(|clk_idx| clock_index_to_slot.get(clk_idx).copied().unwrap_or(0))
            .collect();

        // Pre-group assignments by clock domain
        let mut clock_domain_assigns: Vec<Vec<(usize, usize)>> = vec![Vec::new(); clock_indices.len()];
        for (seq_idx, &domain_idx) in seq_clock_slots.iter().enumerate() {
            if domain_idx < clock_domain_assigns.len() {
                clock_domain_assigns[domain_idx].push((seq_idx, seq_targets[seq_idx]));
            }
        }

        // Initialize memory arrays
        let mut memory_ranges = Vec::new();
        let mut wide_memory_words = Vec::new();
        let mut memory_name_to_idx = HashMap::new();
        for (idx, mem) in ir.memories.iter().enumerate() {
            let start = signals.len();
            let end = start.checked_add(mem.depth).ok_or("Memory size overflow")?;
            signals.resize(end, 0);
            let mut high = Vec::new();
            mem.restore_image(&mut signals[start..end], &mut high);
            memory_ranges.push(start..end);
            wide_memory_words.push(high);
            memory_name_to_idx.insert(mem.name.clone(), idx);
        }

        Self::resolve_signal_indices_in_ir(&mut ir, &name_to_idx);
        let expr_ref_use_counts = ir.expr_ref_use_counts();
        let expr_ref_complexities = Self::compute_expr_ref_complexities(&ir);

        let mut wide_signal_words: Vec<Vec<u64>> = widths.iter()
            .map(|&width| vec![0; width.div_ceil(64).saturating_sub(2)])
            .collect();
        for (idx, value) in &reset_values {
            if widths[*idx] > 128 {
                wide_signal_words[*idx] = value.high_words(widths[*idx]);
            }
        }
        let compiled_wide_signal_words = widths
            .iter()
            .enumerate()
            .map(|(idx, &width)| {
                if width > 128 {
                    let value = RuntimeValue::from_split_words(signals[idx], &wide_signal_words[idx], width);
                    Self::compiled_high_words_for_runtime_value(&value, width)
                } else {
                    [0; COMPILED_WIDE_SIGNAL_WORDS]
                }
            })
            .collect();
        let compiled_wide_indices = widths.iter().enumerate()
            .filter_map(|(idx, &width)| (129..=256).contains(&width).then_some(idx))
            .collect();
        let compiled_overwide_signal_ptrs = widths
            .iter()
            .enumerate()
            .map(|(idx, &width)| {
                if width > 256 {
                    wide_signal_words[idx].as_ptr()
                } else {
                    std::ptr::null()
                }
            })
            .collect();
        let has_overwide_tick_helper_state =
            widths.iter().any(|&width| width > 128) || ir.memories.iter().any(|memory| memory.width > 128);

        let mut sim = Self {
            ir,
            signals,
            wide_signal_words,
            compiled_wide_signal_words,
            compiled_wide_indices,
            compiled_overwide_signal_ptrs,
            widths,
            name_to_idx,
            expr_ref_use_counts,
            expr_ref_complexities,
            runtime_expr_cache: RefCell::new(RuntimeExprEvalCache::new(expr_count)),
            input_names,
            output_names,
            reset_values,
            comb_assigns: Vec::new(),
            runtime_comb_assigns: Vec::new(),
            compiled_comb_assign_indices: Vec::new(),
            next_regs,
            wide_next_reg_words,
            seq_exprs,
            seq_targets,
            seq_clocks,
            clock_indices,
            direct_clock,
            async_resets,
            prev_clock_values,
            clock_domain_assigns,
            tick_rising_clocks: vec![false; clock_domain_count],
            memory_ranges,
            wide_memory_words,
            memory_name_to_idx,
            compiled_lib: None,
            #[cfg(not(feature = "aot"))]
            compiled_eval_fn: None,
            #[cfg(not(feature = "aot"))]
            compiled_tick_fn: None,
            #[cfg(not(feature = "aot"))]
            compiled_sample_fn: None,
            #[cfg(feature = "aot")]
            compiled_sample_fn: crate::aot_generated::COMPILED_SAMPLE,
            compiled_samples: Vec::new(),
            compiled: cfg!(feature = "aot"),
            has_overwide_tick_helper_state,
        };

        let flat_assign_indices: Vec<usize> = (0..sim.ir.assigns.len()).collect();
        sim.comb_assigns = flat_assign_indices
            .iter()
            .filter_map(|&assign_idx| {
                let assign = sim.ir.assigns.get(assign_idx)?;
                sim.name_to_idx
                    .get(&assign.target)
                    .copied()
                    .map(|target_idx| (target_idx, assign_idx))
            })
            .collect();
        let (compiled_comb_assign_indices, runtime_comb_assigns) =
            sim.partition_compiled_comb_assigns(&flat_assign_indices);
        sim.compiled_comb_assign_indices = compiled_comb_assign_indices;
        sim.runtime_comb_assigns = runtime_comb_assigns;

        // Unlike combinational assignments, all inputs have already
        // settled when an edge samples them, including runtime-only nets.
        let settled = HashSet::new();
        sim.compiled_samples = sim.seq_exprs.iter().enumerate().map(|(seq, &(process, stmt))| {
            let expr = &sim.ir.processes[process].statements[stmt].expr;
            sim.widths[sim.seq_targets[seq]] <= 128 && expr.width() <= 128
                && !sim.expr_requires_runtime_eval(expr, &settled)
        }).collect();

        Ok(sim)
    }

    pub fn compute_mask(width: usize) -> SignalValue {
        wide_mask(width)
    }

    pub fn compile_fast_path_tick_helper_blocked(&self, include_tick_helpers: bool) -> bool {
        include_tick_helpers && self.has_overwide_tick_helper_state
    }

    fn supports_compiled_wide_width(width: usize) -> bool {
        width > 128 && width <= 256
    }

    fn expr_requires_runtime_eval(
        &self,
        expr: &ExprDef,
        runtime_signals: &HashSet<usize>,
    ) -> bool {
        self.requires_runtime(expr, runtime_signals, &mut HashSet::new())
    }

    // Eligibility is an OR over the reachable nodes. Once a reference
    // succeeds the query ends. A second visit can only repeat a false
    // result. Keep the set local because runtime_signals changes by pass.
    fn requires_runtime(
        &self,
        expr: &ExprDef,
        runtime_signals: &HashSet<usize>,
        seen: &mut HashSet<usize>,
    ) -> bool {
        if let ExprDef::ExprRef { id, .. } = expr {
            if !seen.insert(*id) {
                return false;
            }
        }
        match self.resolve_expr(expr) {
            ExprDef::Signal { name, width } => {
                if *width > 256 {
                    return true;
                }

                self.name_to_idx
                    .get(name)
                    .copied()
                    .map(|idx| runtime_signals.contains(&idx))
                    .unwrap_or(false)
            }
            ExprDef::SignalIndex { idx, width } => *width > 256 || runtime_signals.contains(idx),
            ExprDef::Literal { width, .. } => *width > 256,
            ExprDef::ExprRef { .. } => false,
            ExprDef::UnaryOp { op, operand, width } => {
                *width > 256 || (operand.width() > 128 && !matches!(op.as_str(), "~" | "not"))
                    || self.requires_runtime(operand, runtime_signals, seen)
            }
            ExprDef::BinaryOp {
                op,
                left,
                right,
                width,
                ..
            } => {
                if *width > 256 {
                    return true;
                }
                if Self::supports_compiled_wide_width(*width) {
                    !matches!(op.as_str(), "|" | "&" | "^" | "<<" | ">>")
                        || self.requires_runtime(left, runtime_signals, seen)
                        || self.requires_runtime(right, runtime_signals, seen)
                } else {
                    left.width() > 128 || right.width() > 128
                        || self.requires_runtime(left, runtime_signals, seen)
                        || self.requires_runtime(right, runtime_signals, seen)
                }
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                width,
            } => {
                *width > 256
                    || self.requires_runtime(condition, runtime_signals, seen)
                    || self.requires_runtime(when_true, runtime_signals, seen)
                    || self.requires_runtime(when_false, runtime_signals, seen)
            }
            ExprDef::Slice { base, width, .. } => {
                if *width > 256 {
                    true
                } else {
                    match self.resolve_expr(base) {
                    ExprDef::Signal { width: base_width, .. }
                    | ExprDef::SignalIndex { width: base_width, .. }
                        if *base_width > 256 =>
                    {
                        false
                    }
                    _ => self.requires_runtime(base, runtime_signals, seen),
                    }
                }
            }
            ExprDef::Concat { parts, width } => {
                *width > 256
                    || parts
                        .iter()
                        .any(|part| self.requires_runtime(part, runtime_signals, seen))
            }
            ExprDef::Resize { expr, width } => {
                *width > 256 || self.requires_runtime(expr, runtime_signals, seen)
            }
            ExprDef::MemRead {
                memory,
                addr,
                width,
            } => {
                *width > 128
                    || self
                        .memory_name_to_idx
                        .get(memory)
                        .and_then(|&idx| self.ir.memories.get(idx))
                        .map(|memory| memory.width > 128)
                        .unwrap_or(false)
                    || self.requires_runtime(addr, runtime_signals, seen)
            }
        }
    }

    fn partition_compiled_comb_assigns(
        &self,
        assign_indices: &[usize],
    ) -> (Vec<usize>, Vec<(usize, usize)>) {
        let mut runtime_signals: HashSet<usize> = self
            .widths
            .iter()
            .enumerate()
            .filter_map(|(idx, &width)| if width > 256 { Some(idx) } else { None })
            .collect();

        loop {
            let mut changed = false;

            for &assign_idx in assign_indices {
                let Some(assign) = self.ir.assigns.get(assign_idx) else {
                    continue;
                };
                let Some(&target_idx) = self.name_to_idx.get(&assign.target) else {
                    continue;
                };

                let target_width = self.widths.get(target_idx).copied().unwrap_or(0);
                if target_width > 256
                    || runtime_signals.contains(&target_idx)
                    || self.expr_requires_runtime_eval(&assign.expr, &runtime_signals)
                {
                    changed |= runtime_signals.insert(target_idx);
                }
            }

            if !changed {
                break;
            }
        }

        let mut compiled_comb_assign_indices = Vec::new();
        let mut runtime_comb_assigns = Vec::new();

        for &assign_idx in assign_indices {
            let Some(assign) = self.ir.assigns.get(assign_idx) else {
                continue;
            };
            let Some(&target_idx) = self.name_to_idx.get(&assign.target) else {
                continue;
            };

            if runtime_signals.contains(&target_idx)
                || self.expr_requires_runtime_eval(&assign.expr, &runtime_signals)
            {
                runtime_comb_assigns.push((target_idx, assign_idx));
            } else {
                compiled_comb_assign_indices.push(assign_idx);
            }
        }

        (compiled_comb_assign_indices, runtime_comb_assigns)
    }

    fn signal_runtime_value(&self, idx: usize, width: usize) -> RuntimeValue {
        if width <= 128 {
            let low = self.signals.get(idx).copied().unwrap_or(0);
            return RuntimeValue::Narrow(low & Self::compute_mask(width));
        }
        let low = self.signals.get(idx).copied().unwrap_or(0);
        let high_words = self.wide_signal_words.get(idx).map(Vec::as_slice).unwrap_or(&[]);
        RuntimeValue::from_split_words(low, high_words, width).mask(width)
    }

    fn refresh_compiled_overwide_signal_ptr(&mut self, idx: usize, width: usize) {
        if idx >= self.compiled_overwide_signal_ptrs.len() {
            return;
        }

        self.compiled_overwide_signal_ptrs[idx] = if width > 256 {
            self.wide_signal_words
                .get(idx)
                .map(|words| words.as_ptr())
                .unwrap_or(std::ptr::null())
        } else {
            std::ptr::null()
        };
    }

    fn store_signal_runtime_value(&mut self, idx: usize, width: usize, value: RuntimeValue) {
        let masked = value.mask(width);
        self.signals[idx] = masked.low_u128() & Self::compute_mask(width.min(128));
        if width > 128 {
            self.wide_signal_words[idx] = masked.high_words(width);
            self.compiled_wide_signal_words[idx] =
                Self::compiled_high_words_for_runtime_value(&masked, width);
            self.refresh_compiled_overwide_signal_ptr(idx, width);
        } else if idx < self.compiled_wide_signal_words.len() {
            self.compiled_wide_signal_words[idx] = [0; COMPILED_WIDE_SIGNAL_WORDS];
            self.refresh_compiled_overwide_signal_ptr(idx, width);
        }
    }

    fn store_next_reg_runtime_value(&mut self, idx: usize, target_width: usize, value: RuntimeValue) {
        let masked = value.mask(target_width);
        self.next_regs[idx] = masked.low_u128() & Self::compute_mask(target_width.min(128));
        if target_width > 128 {
            self.wide_next_reg_words[idx] = masked.high_words(target_width);
        }
    }

    fn next_reg_runtime_value(&self, idx: usize, width: usize) -> RuntimeValue {
        if width <= 128 {
            let low = self.next_regs.get(idx).copied().unwrap_or(0);
            return RuntimeValue::Narrow(low & Self::compute_mask(width));
        }
        let low = self.next_regs.get(idx).copied().unwrap_or(0);
        let high_words = self.wide_next_reg_words.get(idx).map(Vec::as_slice).unwrap_or(&[]);
        RuntimeValue::from_split_words(low, high_words, width).mask(width)
    }

    fn compiled_high_words_for_runtime_value(
        value: &RuntimeValue,
        width: usize,
    ) -> [u64; COMPILED_WIDE_SIGNAL_WORDS] {
        let mut out = [0u64; COMPILED_WIDE_SIGNAL_WORDS];
        if width <= 128 {
            return out;
        }

        for (index, word) in value
            .high_words(width)
            .into_iter()
            .take(COMPILED_WIDE_SIGNAL_WORDS)
            .enumerate()
        {
            out[index] = word;
        }

        out
    }

    fn sync_compiled_wide_signal_words_from_fast_path(&mut self) {
        for &idx in &self.compiled_wide_indices {
            let word_count = self.widths[idx].div_ceil(64) - 2;
            let words = &mut self.wide_signal_words[idx];
            words.resize(word_count, 0);
            words.copy_from_slice(&self.compiled_wide_signal_words[idx][..word_count]);
        }
    }

    fn memory_runtime_value(&self, memory_idx: usize, width: usize, addr: usize) -> RuntimeValue {
        let low = self.memory_ranges.get(memory_idx)
            .and_then(|range| self.signals[range.clone()].get(addr))
            .copied()
            .unwrap_or(0);
        if width <= 128 {
            return RuntimeValue::Narrow(low & Self::compute_mask(width));
        }
        let high_words = self
            .wide_memory_words
            .get(memory_idx)
            .and_then(|mem| mem.get(addr))
            .map(Vec::as_slice)
            .unwrap_or(&[]);
        RuntimeValue::from_split_words(low, high_words, width).mask(width)
    }

    fn store_memory_runtime_value(&mut self, memory_idx: usize, width: usize, addr: usize, value: RuntimeValue) {
        let masked = value.mask(width);
        let low = masked.low_u128() & Self::compute_mask(width.min(128));

        let Some(range) = self.memory_ranges.get(memory_idx) else {
            return;
        };
        let Some(cell) = self.signals[range.clone()].get_mut(addr) else {
            return;
        };
        *cell = low;

        if width > 128 {
            if let Some(words) = self
                .wide_memory_words
                .get_mut(memory_idx)
                .and_then(|mem| mem.get_mut(addr))
            {
                *words = masked.high_words(width);
            }
        }
    }

    pub fn mask_const(width: usize) -> String {
        if width == 0 {
            "0u128".to_string()
        } else if width >= 128 {
            "u128::MAX".to_string()
        } else {
            format!("0x{:X}u128", (1u128 << width) - 1)
        }
    }

    pub fn value_const(value: SignalValue) -> String {
        format!("0x{:X}u128", value)
    }

    fn expr_complexity_cap() -> u32 {
        SINGLE_USE_EXPR_MATERIALIZE_COMPLEXITY_THRESHOLD.saturating_add(1)
    }

    fn capped_expr_complexity_add(lhs: u32, rhs: u32) -> u32 {
        lhs.saturating_add(rhs).min(Self::expr_complexity_cap())
    }

    fn expr_inline_complexity(expr: &ExprDef, expr_ref_complexities: &[u32]) -> u32 {
        match expr {
            ExprDef::Signal { .. } | ExprDef::SignalIndex { .. } | ExprDef::Literal { .. } => 1,
            ExprDef::ExprRef { id, .. } => expr_ref_complexities
                .get(*id)
                .copied()
                .unwrap_or(1)
                .max(1),
            ExprDef::UnaryOp { operand, .. } => {
                Self::capped_expr_complexity_add(1, Self::expr_inline_complexity(operand, expr_ref_complexities))
            }
            ExprDef::BinaryOp { left, right, .. } => {
                let left_score = Self::expr_inline_complexity(left, expr_ref_complexities);
                let right_score = Self::expr_inline_complexity(right, expr_ref_complexities);
                Self::capped_expr_complexity_add(1, Self::capped_expr_complexity_add(left_score, right_score))
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => {
                let cond = Self::expr_inline_complexity(condition, expr_ref_complexities);
                let when_true = Self::expr_inline_complexity(when_true, expr_ref_complexities);
                let when_false = Self::expr_inline_complexity(when_false, expr_ref_complexities);
                Self::capped_expr_complexity_add(
                    1,
                    Self::capped_expr_complexity_add(cond, Self::capped_expr_complexity_add(when_true, when_false)),
                )
            }
            ExprDef::Slice { base, .. } => {
                Self::capped_expr_complexity_add(1, Self::expr_inline_complexity(base, expr_ref_complexities))
            }
            ExprDef::Concat { parts, .. } => {
                let mut total = 1u32;
                for part in parts {
                    total = Self::capped_expr_complexity_add(
                        total,
                        Self::expr_inline_complexity(part, expr_ref_complexities),
                    );
                    if total >= Self::expr_complexity_cap() {
                        break;
                    }
                }
                total
            }
            ExprDef::Resize { expr, .. } => {
                Self::capped_expr_complexity_add(1, Self::expr_inline_complexity(expr, expr_ref_complexities))
            }
            ExprDef::MemRead { addr, .. } => {
                Self::capped_expr_complexity_add(1, Self::expr_inline_complexity(addr, expr_ref_complexities))
            }
        }
    }

    fn collect_expr_ref_ids(expr: &ExprDef, out: &mut Vec<usize>) {
        match expr {
            ExprDef::Signal { .. } | ExprDef::SignalIndex { .. } | ExprDef::Literal { .. } => {}
            ExprDef::ExprRef { id, .. } => out.push(*id),
            ExprDef::UnaryOp { operand, .. } => Self::collect_expr_ref_ids(operand, out),
            ExprDef::BinaryOp { left, right, .. } => {
                Self::collect_expr_ref_ids(left, out);
                Self::collect_expr_ref_ids(right, out);
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => {
                Self::collect_expr_ref_ids(condition, out);
                Self::collect_expr_ref_ids(when_true, out);
                Self::collect_expr_ref_ids(when_false, out);
            }
            ExprDef::Slice { base, .. } => Self::collect_expr_ref_ids(base, out),
            ExprDef::Concat { parts, .. } => {
                for part in parts {
                    Self::collect_expr_ref_ids(part, out);
                }
            }
            ExprDef::Resize { expr, .. } => Self::collect_expr_ref_ids(expr, out),
            ExprDef::MemRead { addr, .. } => Self::collect_expr_ref_ids(addr, out),
        }
    }

    fn compute_expr_ref_complexities(ir: &ModuleIR) -> Vec<u32> {
        let mut scores = vec![1u32; ir.exprs.len()];
        let mut state = vec![0u8; ir.exprs.len()];
        let mut deps = Vec::new();

        for start in 0..ir.exprs.len() {
            if state[start] == 2 {
                continue;
            }

            let mut stack = vec![(start, false)];
            while let Some((id, expanded)) = stack.pop() {
                if id >= ir.exprs.len() || state[id] == 2 {
                    continue;
                }

                if expanded {
                    scores[id] = Self::expr_inline_complexity(&ir.exprs[id], &scores);
                    state[id] = 2;
                    continue;
                }

                if state[id] == 1 {
                    continue;
                }

                state[id] = 1;
                stack.push((id, true));
                deps.clear();
                Self::collect_expr_ref_ids(&ir.exprs[id], &mut deps);
                for dep in deps.iter().rev() {
                    if *dep < ir.exprs.len() && state[*dep] == 0 {
                        stack.push((*dep, false));
                    }
                }
            }
        }

        scores
    }

    fn resolve_expr<'a>(&'a self, expr: &'a ExprDef) -> &'a ExprDef {
        match expr {
            ExprDef::ExprRef { id, .. } => self
                .ir
                .exprs
                .get(*id)
                .map(|inner| self.resolve_expr(inner))
                .unwrap_or(expr),
            _ => expr,
        }
    }

    pub fn expr_width(&self, expr: &ExprDef) -> usize {
        match self.resolve_expr(expr) {
            ExprDef::Signal { width, .. } => *width,
            ExprDef::SignalIndex { width, .. } => *width,
            ExprDef::Literal { width, .. } => *width,
            ExprDef::ExprRef { width, .. } => *width,
            ExprDef::UnaryOp { width, .. } => *width,
            ExprDef::BinaryOp { width, .. } => *width,
            ExprDef::Mux { width, .. } => *width,
            ExprDef::Slice { width, .. } => *width,
            ExprDef::Concat { width, .. } => *width,
            ExprDef::Resize { width, .. } => *width,
            ExprDef::MemRead { width, .. } => *width,
        }
    }

    fn same_repeatable_concat_expr(&self, lhs: &ExprDef, rhs: &ExprDef) -> bool {
        match (self.resolve_expr(lhs), self.resolve_expr(rhs)) {
            (
                ExprDef::Signal { name: lhs_name, width: lhs_width },
                ExprDef::Signal { name: rhs_name, width: rhs_width },
            ) => lhs_name == rhs_name && lhs_width == rhs_width,
            (
                ExprDef::SignalIndex { idx: lhs_idx, width: lhs_width },
                ExprDef::SignalIndex { idx: rhs_idx, width: rhs_width },
            ) => lhs_idx == rhs_idx && lhs_width == rhs_width,
            (
                ExprDef::Literal { value: lhs_value, width: lhs_width, .. },
                ExprDef::Literal { value: rhs_value, width: rhs_width, .. },
            ) => lhs_value == rhs_value && lhs_width == rhs_width,
            (
                ExprDef::Slice { base: lhs_base, low: lhs_low, width: lhs_width, .. },
                ExprDef::Slice { base: rhs_base, low: rhs_low, width: rhs_width, .. },
            ) => lhs_low == rhs_low && lhs_width == rhs_width && self.same_repeatable_concat_expr(lhs_base, rhs_base),
            _ => false,
        }
    }

    fn repeated_concat_part<'a>(&self, parts: &'a [ExprDef], total_width: usize) -> Option<(&'a ExprDef, usize, usize)> {
        let first = parts.first()?;
        let part_width = self.expr_width(first);
        if part_width == 0 {
            return None;
        }

        let repeat_count = parts.len();
        if part_width.saturating_mul(repeat_count) != total_width {
            return None;
        }

        if !parts
            .iter()
            .all(|part| self.expr_width(part) == part_width && self.same_repeatable_concat_expr(first, part))
        {
            return None;
        }

        Some((first, part_width, repeat_count))
    }

    pub fn compile_fast_path_blocker(&self, include_tick_helpers: bool) -> Option<String> {
        if include_tick_helpers && !self.runtime_comb_assigns.is_empty() {
            let samples = self
                .runtime_comb_assigns
                .iter()
                .take(8)
                .filter_map(|(_, assign_idx)| self.ir.assigns.get(*assign_idx))
                .map(|assign| assign.target.clone())
                .collect::<Vec<_>>();
            let sample_text = if samples.is_empty() {
                String::new()
            } else {
                format!("; first targets: {}", samples.join(", "))
            };
            return Some(format!(
                "compiled fast path with tick helpers requires runtime fallback for {} combinational assigns{}",
                self.runtime_comb_assigns.len(),
                sample_text
            ));
        }

        if self.compile_fast_path_tick_helper_blocked(include_tick_helpers) {
            return Some(
                "compiled fast path does not support overwide (>128-bit) runtime signals when tick helpers are required"
                    .to_string(),
            );
        }

        None
    }

    fn shed_compiled_ir_state(&mut self) {
        if !self.runtime_comb_assigns.is_empty() {
            return;
        }

        self.comb_assigns.clear();
        self.comb_assigns.shrink_to_fit();

        self.ir.name.clear();
        self.ir.ports.clear();
        self.ir.ports.shrink_to_fit();
        self.ir.nets.clear();
        self.ir.nets.shrink_to_fit();
        self.ir.regs.clear();
        self.ir.regs.shrink_to_fit();
        self.ir.assigns.clear();
        self.ir.assigns.shrink_to_fit();
        // A scheduled tick can still visit shared expressions through
        // wide registers and memory ports. Keep their memoization live.
        if self.compiled_tick().is_some() {
            self.expr_ref_use_counts = Vec::new();
        }
        self.expr_ref_complexities.clear();
        self.expr_ref_complexities.shrink_to_fit();

        for process in &mut self.ir.processes {
            process.name.clear();
            process.clock = None;
            for stmt in &mut process.statements {
                stmt.target.clear();
            }
        }
    }

    pub fn shed_batched_gameboy_state(&mut self) {
        if self.compiled_tick().is_none() || !self.runtime_comb_assigns.is_empty() {
            return;
        }

        self.shed_compiled_ir_state();

        self.clock_domain_assigns.clear();
        self.clock_domain_assigns.shrink_to_fit();
        // The compiled model still uses next_regs and prev_clock_values on
        // every edge, and evaluate() still needs the clock index mapping.
        self.seq_exprs.clear();
        self.seq_exprs.shrink_to_fit();
        self.seq_targets.clear();
        self.seq_targets.shrink_to_fit();
        self.seq_clocks.clear();
        self.seq_clocks.shrink_to_fit();

        self.ir.exprs.clear();
        self.ir.exprs.shrink_to_fit();
        self.ir.processes.clear();
        self.ir.processes.shrink_to_fit();
        self.ir.write_ports.clear();
        self.ir.write_ports.shrink_to_fit();
        for memory in &mut self.ir.memories {
            memory.initial_data.clear();
            memory.initial_data.shrink_to_fit();
        }

        self.wide_memory_words.clear();
        self.wide_memory_words.shrink_to_fit();
    }

    #[inline(always)]
    fn evaluate_no_clock_capture(&mut self) {
        if !self.compiled {
            return;
        }
        #[cfg(feature = "aot")]
        unsafe {
            crate::aot_generated::evaluate(
                self.signals.as_mut_ptr(),
                self.compiled_wide_signal_words.as_ptr() as *const u64,
                self.compiled_overwide_signal_ptrs.as_ptr(),
                self.signals.len(),
            );
        }
        #[cfg(not(feature = "aot"))]
        {
            let func = self
                .compiled_eval_fn
                .expect("compiled evaluate function not bound");
            unsafe {
                func(
                    self.signals.as_mut_ptr(),
                    self.compiled_wide_signal_words.as_ptr() as *const u64,
                    self.compiled_overwide_signal_ptrs.as_ptr(),
                    self.signals.len(),
                );
            }
        }

        self.sync_compiled_wide_signal_words_from_fast_path();

        if self.runtime_comb_assigns.is_empty() {
            return;
        }

        let cache = self.runtime_expr_cache.get_mut() as *mut RuntimeExprEvalCache;
        unsafe {
            (*cache).next_epoch();
            for assign_pos in 0..self.runtime_comb_assigns.len() {
                let (target_idx, assign_idx) = self.runtime_comb_assigns[assign_pos];
                let Some(assign) = self.ir.assigns.get(assign_idx) else {
                    continue;
                };
                let width = self.widths.get(target_idx).copied().unwrap_or(0);
                let value = self.eval_expr_runtime_with_cache(&assign.expr, &mut *cache);
                self.store_signal_runtime_value(target_idx, width, value);
            }
        }
    }

    fn expression_pool(&self) -> &[ExprDef] {
        &self.ir.exprs
    }

    fn memory_layout(&self, index: usize) -> Option<(usize, usize)> {
        self.ir.memories.get(index).map(|mem| (mem.depth, mem.width))
    }

    fn sample_next_regs(&mut self) {
        if let Some(sample) = self.compiled_sample_fn {
            // The evaluator and sampler come from the same generated unit.
            // Both read pre-edge signals. Only the sampler writes next_regs.
            unsafe {
                sample(
                    self.signals.as_mut_ptr(),
                    self.compiled_wide_signal_words.as_ptr().cast(),
                    self.compiled_overwide_signal_ptrs.as_ptr(),
                    self.next_regs.as_mut_ptr(),
                );
            }
        }
        self.runtime_expr_cache.get_mut().next_epoch();
        for slot in 0..self.clock_domain_assigns.len() {
            if !self.tick_rising_clocks[slot] {
                continue;
            }
            for index in 0..self.clock_domain_assigns[slot].len() {
                let (seq, target) = self.clock_domain_assigns[slot][index];
                if self.compiled_sample_fn.is_some() && self.compiled_samples[seq] {
                    continue;
                }
                let (process, stmt) = self.seq_exprs[seq];
                let expr = &self.ir.processes[process].statements[stmt].expr;
                let value = self.eval_expr_runtime_with_cache(expr, &mut self.runtime_expr_cache.borrow_mut());
                self.store_next_reg_runtime_value(seq, self.widths[target], value);
            }
        }
    }

    fn apply_write_ports_on_edge(&mut self) {
        if self.ir.write_ports.is_empty() {
            return;
        }

        let mut writes: Vec<(usize, usize, usize, RuntimeValue)> = Vec::new();
        let cache = self.runtime_expr_cache.get_mut() as *mut RuntimeExprEvalCache;
        unsafe {
            (*cache).next_epoch();
            for wp in &self.ir.write_ports {
                let Some(&memory_idx) = self.memory_name_to_idx.get(&wp.memory) else {
                    continue;
                };
                let Some(memory) = self.ir.memories.get(memory_idx) else {
                    continue;
                };
                if memory.depth == 0 {
                    continue;
                }
                let Some(&clock_idx) = self.name_to_idx.get(&wp.clock) else {
                    continue;
                };
                let slot = self.clock_indices.binary_search(&clock_idx).expect("memory clock");
                if !self.tick_rising_clocks[slot] {
                    continue;
                }
                if (self.eval_expr_runtime_with_cache(&wp.enable, &mut *cache).low_u128() & 1) == 0 {
                    continue;
                }

                let addr = (self.eval_expr_runtime_with_cache(&wp.addr, &mut *cache).low_u128() as usize) % memory.depth;
                let data = self.eval_expr_runtime_with_cache(&wp.data, &mut *cache).mask(memory.width);
                writes.push((memory_idx, addr, memory.width, data));
            }
        }

        for (memory_idx, addr, width, value) in writes {
            self.store_memory_runtime_value(memory_idx, width, addr, value);
        }
    }

    pub fn evaluate(&mut self) {
        self.settle_combinational();

        // Update prev_clock_values to current clock values after evaluation
        // This ensures that after poke('clk', 0); evaluate(), prev_clock_values will be 0,
        // so the subsequent tick() will properly detect the rising edge (0->1)
        for (list_idx, &clk_idx) in self.clock_indices.iter().enumerate() {
            if list_idx < self.prev_clock_values.len() {
                self.prev_clock_values[list_idx] = self.signals[clk_idx];
            }
        }
    }

    pub fn poke(&mut self, name: &str, value: u64) -> Result<(), String> {
        self.poke_wide(name, value as SignalValue)
    }

    pub fn poke_wide(&mut self, name: &str, value: SignalValue) -> Result<(), String> {
        if let Some(&idx) = self.name_to_idx.get(name) {
            let width = self.widths.get(idx).copied().unwrap_or(64);
            self.store_signal_runtime_value(idx, width, RuntimeValue::from_u128(value, width));
            Ok(())
        } else {
            Err(format!("Unknown signal: {}", name))
        }
    }

    pub fn peek(&self, name: &str) -> Result<u64, String> {
        Ok(self.peek_wide(name)? as u64)
    }

    pub fn peek_wide(&self, name: &str) -> Result<SignalValue, String> {
        if let Some(&idx) = self.name_to_idx.get(name) {
            let width = self.widths.get(idx).copied().unwrap_or(64);
            Ok(self.signal_runtime_value(idx, width).low_u128())
        } else {
            Err(format!("Unknown signal: {}", name))
        }
    }

    pub fn poke_word_by_name(&mut self, name: &str, word_idx: usize, value: u64) -> Result<(), String> {
        if let Some(&idx) = self.name_to_idx.get(name) {
            self.poke_word_by_idx(idx, word_idx, value);
            Ok(())
        } else {
            Err(format!("Unknown signal: {}", name))
        }
    }

    pub fn peek_word_by_name(&self, name: &str, word_idx: usize) -> Result<u64, String> {
        if let Some(&idx) = self.name_to_idx.get(name) {
            Ok(self.peek_word_by_idx(idx, word_idx))
        } else {
            Err(format!("Unknown signal: {}", name))
        }
    }

    #[inline(always)]
    pub fn poke_by_idx(&mut self, idx: usize, value: u64) {
        self.poke_wide_by_idx(idx, value as SignalValue);
    }

    #[inline(always)]
    pub fn poke_wide_by_idx(&mut self, idx: usize, value: SignalValue) {
        if idx < self.signal_count() {
            let width = self.widths.get(idx).copied().unwrap_or(64);
            self.store_signal_runtime_value(idx, width, RuntimeValue::from_u128(value, width));
        }
    }

    #[inline(always)]
    pub fn poke_word_by_idx(&mut self, idx: usize, word_idx: usize, value: u64) {
        if idx >= self.signal_count() {
            return;
        }
        let width = self.widths.get(idx).copied().unwrap_or(0);
        let current = self.signal_runtime_value(idx, width);
        let updated = current.with_word(width, word_idx, value);
        self.store_signal_runtime_value(idx, width, updated);
    }

    #[inline(always)]
    pub fn peek_by_idx(&self, idx: usize) -> u64 {
        self.peek_wide_by_idx(idx) as u64
    }

    #[inline(always)]
    pub fn peek_wide_by_idx(&self, idx: usize) -> SignalValue {
        if idx < self.signal_count() {
            let width = self.widths.get(idx).copied().unwrap_or(64);
            self.signal_runtime_value(idx, width).low_u128()
        } else {
            0
        }
    }

    #[inline(always)]
    pub fn peek_word_by_idx(&self, idx: usize, word_idx: usize) -> u64 {
        if idx < self.signal_count() {
            let width = self.widths.get(idx).copied().unwrap_or(0);
            self.signal_runtime_value(idx, width).word(width, word_idx)
        } else {
            0
        }
    }

    pub fn get_signal_idx(&self, name: &str) -> Option<usize> {
        self.name_to_idx.get(name).copied()
    }

    pub fn compiled_tick(&self) -> Option<CompiledTickFn> {
        #[cfg(feature = "aot")]
        return crate::aot_generated::COMPILED_TICK;
        #[cfg(not(feature = "aot"))]
        return self.compiled_tick_fn;
    }

    fn tick_mode(&mut self, settled: bool) {
        if !self.compiled {
            return;
        }

        if let Some(func) = self.compiled_tick() {
            unsafe {
                func(
                    self.signals.as_mut_ptr(),
                    self.signals.len(),
                    self.prev_clock_values.as_mut_ptr(),
                    self.next_regs.as_mut_ptr(),
                    settled,
                );
            }
            return;
        }

        self.tick_scheduled(settled);
    }

    #[inline(always)]
    fn settle_combinational(&mut self) {
        self.evaluate_no_clock_capture();
        // Generated tick helpers must settle resets inside the batch.
        // Other compiled designs use the common arbitrary-width scheduler.
        if self.compiled_tick().is_none() {
            self.settle_async_resets();
        }
    }

    fn commit_sample(&mut self, seq: usize, target: usize) {
        let width = self.widths[target];
        let value = self.next_reg_runtime_value(seq, width);
        self.store_signal_runtime_value(target, width, value);
    }

    pub fn reset(&mut self) {
        for val in self.signals.iter_mut() {
            *val = 0;
        }
        for words in self.wide_signal_words.iter_mut() {
            words.fill(0);
        }
        self.compiled_wide_signal_words.fill([0; COMPILED_WIDE_SIGNAL_WORDS]);
        for reset_idx in 0..self.reset_values.len() {
            let (idx, reset_val) = self.reset_values[reset_idx].clone();
            let width = self.widths.get(idx).copied().unwrap_or(0);
            self.store_signal_runtime_value(idx, width, reset_val);
        }
        for val in self.next_regs.iter_mut() {
            *val = 0;
        }
        for words in self.wide_next_reg_words.iter_mut() {
            words.fill(0);
        }
        for val in self.prev_clock_values.iter_mut() {
            *val = 0;
        }

        // The buffer was cleared above. Restore this instance's ROM and RAM.
        for ((range, mem), high) in self.memory_ranges.iter().zip(&self.ir.memories).zip(&mut self.wide_memory_words) {
            mem.restore_image(&mut self.signals[range.clone()], high);
        }
    }

    pub fn signal_count(&self) -> usize {
        self.widths.len()
    }

    pub fn reg_count(&self) -> usize {
        self.seq_targets.len()
    }

    // ========================================================================
    // Dependency Analysis
    // ========================================================================

    /// Extract signal indices that an expression depends on
    pub fn expr_dependencies(&self, expr: &ExprDef) -> HashSet<usize> {
        let mut deps = HashSet::new();
        self.collect_expr_deps(expr, &mut deps, &mut HashSet::new());
        deps
    }

    fn collect_expr_deps(
        &self,
        expr: &ExprDef,
        deps: &mut HashSet<usize>,
        seen: &mut HashSet<usize>,
    ) {
        if let ExprDef::ExprRef { id, .. } = expr {
            if !seen.insert(*id) {
                return;
            }
        }
        match self.resolve_expr(expr) {
            ExprDef::Signal { name, .. } => {
                if let Some(&idx) = self.name_to_idx.get(name) {
                    deps.insert(idx);
                }
            }
            ExprDef::SignalIndex { idx, .. } => {
                deps.insert(*idx);
            }
            ExprDef::Literal { .. } => {}
            ExprDef::ExprRef { .. } => {}
            ExprDef::UnaryOp { operand, .. } => {
                self.collect_expr_deps(operand, deps, seen);
            }
            ExprDef::BinaryOp { left, right, .. } => {
                self.collect_expr_deps(left, deps, seen);
                self.collect_expr_deps(right, deps, seen);
            }
            ExprDef::Mux { condition, when_true, when_false, .. } => {
                self.collect_expr_deps(condition, deps, seen);
                self.collect_expr_deps(when_true, deps, seen);
                self.collect_expr_deps(when_false, deps, seen);
            }
            ExprDef::Slice { base, .. } => {
                self.collect_expr_deps(base, deps, seen);
            }
            ExprDef::Concat { parts, .. } => {
                for part in parts {
                    self.collect_expr_deps(part, deps, seen);
                }
            }
            ExprDef::Resize { expr, .. } => {
                self.collect_expr_deps(expr, deps, seen);
            }
            ExprDef::MemRead { addr, .. } => {
                self.collect_expr_deps(addr, deps, seen);
            }
        }
    }

    /// Find ALL clock domain indices that are derived from a given input clock signal
    /// This traces signal propagation to find which clocks in clock_indices
    /// are derived from the input clock (either directly or via assignment)
    pub fn find_clock_domains_for_input(&self, input_clk_idx: usize) -> Vec<usize> {
        let mut domains = Vec::new();

        // First check if input clock is directly in clock_indices
        if let Some(pos) = self.clock_indices.iter().position(|&ci| ci == input_clk_idx) {
            domains.push(pos);
        }

        // Find all signals that are direct copies of the input clock
        // These are assignments of the form: signals[X] = signals[input_clk_idx]
        for assign in &self.ir.assigns {
            let source_idx = match self.resolve_expr(&assign.expr) {
                ExprDef::Signal { name, .. } => self.name_to_idx.get(name).copied(),
                ExprDef::SignalIndex { idx, .. } => Some(*idx),
                _ => None,
            };
            if source_idx == Some(input_clk_idx) {
                // Found an assignment that copies from input clock
                if let Some(&target_idx) = self.name_to_idx.get(&assign.target) {
                    // Check if this target is in clock_indices
                    if let Some(pos) = self.clock_indices.iter().position(|&ci| ci == target_idx) {
                        if !domains.contains(&pos) {
                            domains.push(pos);
                        }
                    }
                }
            }
        }

        // If no domains found, try all domains as fallback (single-clock design assumption)
        if domains.is_empty() && !self.clock_indices.is_empty() {
            domains.extend(0..self.clock_indices.len());
        }

        domains
    }

    // ========================================================================
    // Code Generation
    // ========================================================================

    /// Generate core evaluation and tick code (without example-specific extensions)
    pub fn generate_core_code(&self, include_tick_helpers: bool) -> String {
        let mut code = String::new();

        code.push_str("//! Auto-generated circuit simulation code\n");
        code.push_str("//! Generated by RHDL IR Compiler (Core)\n\n");

        code.push_str("#[derive(Clone, Copy)]\n");
        code.push_str("struct WideValue256 { words: [u64; 4] }\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_zero() -> WideValue256 { WideValue256 { words: [0u64; 4] } }\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_from_u128(value: u128) -> WideValue256 {\n");
        code.push_str("    WideValue256 { words: [value as u64, (value >> 64) as u64, 0u64, 0u64] }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_word_mask(width: usize) -> u64 {\n");
        code.push_str("    let rem = width % 64;\n");
        code.push_str("    if rem == 0 { u64::MAX } else { (1u64 << rem) - 1 }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_mask(mut value: WideValue256, width: usize) -> WideValue256 {\n");
        code.push_str("    if width <= 128 { value.words[2] = 0; value.words[3] = 0; }\n");
        code.push_str("    let count = width.div_ceil(64).max(1).min(4);\n");
        code.push_str("    for idx in count..4 { value.words[idx] = 0; }\n");
        code.push_str("    value.words[count - 1] &= wide_word_mask(width);\n");
        code.push_str("    value\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_load_signal(signals: *mut u128, wide_hi: *const u64, idx: usize) -> WideValue256 {\n");
        code.push_str("    let low = unsafe { *signals.add(idx) };\n");
        code.push_str("    let base = idx * 2;\n");
        code.push_str("    WideValue256 {\n");
        code.push_str("        words: [\n");
        code.push_str("            low as u64,\n");
        code.push_str("            (low >> 64) as u64,\n");
        code.push_str("            unsafe { *wide_hi.add(base) },\n");
        code.push_str("            unsafe { *wide_hi.add(base + 1) },\n");
        code.push_str("        ]\n");
        code.push_str("    }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_store_signal(signals: *mut u128, wide_hi: *const u64, idx: usize, width: usize, value: WideValue256) {\n");
        code.push_str("    let masked = wide_mask(value, width);\n");
        code.push_str("    let low = (masked.words[0] as u128) | ((masked.words[1] as u128) << 64);\n");
        code.push_str("    unsafe {\n");
        code.push_str("        *signals.add(idx) = low;\n");
        code.push_str("        let base = idx * 2;\n");
        code.push_str("        *(wide_hi as *mut u64).add(base) = masked.words[2];\n");
        code.push_str("        *(wide_hi as *mut u64).add(base + 1) = masked.words[3];\n");
        code.push_str("    }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_or(lhs: WideValue256, rhs: WideValue256) -> WideValue256 {\n");
        code.push_str("    WideValue256 { words: [lhs.words[0] | rhs.words[0], lhs.words[1] | rhs.words[1], lhs.words[2] | rhs.words[2], lhs.words[3] | rhs.words[3]] }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_and(lhs: WideValue256, rhs: WideValue256) -> WideValue256 {\n");
        code.push_str("    WideValue256 { words: [lhs.words[0] & rhs.words[0], lhs.words[1] & rhs.words[1], lhs.words[2] & rhs.words[2], lhs.words[3] & rhs.words[3]] }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_xor(lhs: WideValue256, rhs: WideValue256) -> WideValue256 {\n");
        code.push_str("    WideValue256 { words: [lhs.words[0] ^ rhs.words[0], lhs.words[1] ^ rhs.words[1], lhs.words[2] ^ rhs.words[2], lhs.words[3] ^ rhs.words[3]] }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_shift_left(value: WideValue256, shift: usize) -> WideValue256 {\n");
        code.push_str("    if shift == 0 { return value; }\n");
        code.push_str("    if shift >= 256 { return wide_zero(); }\n");
        code.push_str("    let word_shift = shift / 64;\n");
        code.push_str("    let bit_shift = shift % 64;\n");
        code.push_str("    let mut out = [0u64; 4];\n");
        code.push_str("    for idx in (0..4).rev() {\n");
        code.push_str("        if idx < word_shift { continue; }\n");
        code.push_str("        let src = idx - word_shift;\n");
        code.push_str("        out[idx] |= value.words[src] << bit_shift;\n");
        code.push_str("        if bit_shift != 0 && src > 0 { out[idx] |= value.words[src - 1] >> (64 - bit_shift); }\n");
        code.push_str("    }\n");
        code.push_str("    WideValue256 { words: out }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_shift_right(value: WideValue256, shift: usize) -> WideValue256 {\n");
        code.push_str("    if shift == 0 { return value; }\n");
        code.push_str("    if shift >= 256 { return wide_zero(); }\n");
        code.push_str("    let word_shift = shift / 64;\n");
        code.push_str("    let bit_shift = shift % 64;\n");
        code.push_str("    let mut out = [0u64; 4];\n");
        code.push_str("    for idx in 0..4 {\n");
        code.push_str("        let src = idx + word_shift;\n");
        code.push_str("        if src >= 4 { break; }\n");
        code.push_str("        out[idx] |= value.words[src] >> bit_shift;\n");
        code.push_str("        if bit_shift != 0 && src + 1 < 4 { out[idx] |= value.words[src + 1] << (64 - bit_shift); }\n");
        code.push_str("    }\n");
        code.push_str("    WideValue256 { words: out }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_read_word(value: WideValue256, bit_low: usize) -> u64 {\n");
        code.push_str("    let src_word = bit_low / 64;\n");
        code.push_str("    let bit_off = bit_low % 64;\n");
        code.push_str("    if src_word >= 4 { return 0; }\n");
        code.push_str("    let mut out = value.words[src_word] >> bit_off;\n");
        code.push_str("    if bit_off != 0 && src_word + 1 < 4 { out |= value.words[src_word + 1] << (64 - bit_off); }\n");
        code.push_str("    out\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_slice(value: WideValue256, low: usize, width: usize) -> WideValue256 {\n");
        code.push_str("    let mut out = WideValue256 { words: [0u64; 4] };\n");
        code.push_str("    if width == 0 { return out; }\n");
        code.push_str("    out.words[0] = wide_read_word(value, low);\n");
        code.push_str("    if width > 64 { out.words[1] = wide_read_word(value, low + 64); }\n");
        code.push_str("    if width > 128 { out.words[2] = wide_read_word(value, low + 128); }\n");
        code.push_str("    if width > 192 { out.words[3] = wide_read_word(value, low + 192); }\n");
        code.push_str("    wide_mask(out, width)\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_slice_u128(value: WideValue256, low: usize, width: usize) -> u128 {\n");
        code.push_str("    let sliced = wide_slice(value, low, width);\n");
        code.push_str("    ((sliced.words[0] as u128) | ((sliced.words[1] as u128) << 64)) & ");
        code.push_str(&Self::mask_const(128));
        code.push_str("\n}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn overwide_signal_word(signals: *mut u128, overwide_ptrs: *const *const u64, idx: usize, word_idx: usize) -> u64 {\n");
        code.push_str("    let low = unsafe { *signals.add(idx) };\n");
        code.push_str("    match word_idx {\n");
        code.push_str("        0 => low as u64,\n");
        code.push_str("        1 => (low >> 64) as u64,\n");
        code.push_str("        _ => {\n");
        code.push_str("            let ptr = unsafe { *overwide_ptrs.add(idx) };\n");
        code.push_str("            if ptr.is_null() { 0 } else { unsafe { *ptr.add(word_idx - 2) } }\n");
        code.push_str("        }\n");
        code.push_str("    }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn overwide_signal_slice_u128(signals: *mut u128, overwide_ptrs: *const *const u64, idx: usize, low: usize, width: usize) -> u128 {\n");
        code.push_str("    if width == 0 { return 0; }\n");
        code.push_str("    let mut out = 0u128;\n");
        code.push_str("    let mut bit = low;\n");
        code.push_str("    let mut written = 0usize;\n");
        code.push_str("    while written < width {\n");
        code.push_str("        let bit_off = bit % 64;\n");
        code.push_str("        let chunk = (64 - bit_off).min(width - written);\n");
        code.push_str("        let word = overwide_signal_word(signals, overwide_ptrs, idx, bit / 64);\n");
        code.push_str("        let part = if chunk == 64 { word } else { (word >> bit_off) & ((1u64 << chunk) - 1) };\n");
        code.push_str("        out |= (part as u128) << written;\n");
        code.push_str("        bit += chunk;\n");
        code.push_str("        written += chunk;\n");
        code.push_str("    }\n");
        code.push_str("    out & ");
        code.push_str(&Self::mask_const(128));
        code.push_str("\n}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn dynamic_mask_u128(width: usize) -> u128 {\n");
        code.push_str("    if width == 0 { 0u128 } else if width >= 128 { u128::MAX } else { (1u128 << width) - 1 }\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn slice_u128(value: u128, low: usize, width: usize) -> u128 {\n");
        code.push_str("    (value >> low) & dynamic_mask_u128(width)\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn signal_slice_u128(signals: *mut u128, idx: usize, low: usize, width: usize) -> u128 {\n");
        code.push_str("    slice_u128(unsafe { *signals.add(idx) }, low, width)\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn bool_to_u128(value: bool) -> u128 {\n");
        code.push_str("    value as u8 as u128\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn mux_u128(cond: u128, when_true: u128, when_false: u128, mask: u128) -> u128 {\n");
        code.push_str("    (if cond != 0 { when_true } else { when_false }) & mask\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn repeat_pattern_u128(value: u128, part_width: usize, repeat_count: usize) -> u128 {\n");
        code.push_str("    let masked = value & dynamic_mask_u128(part_width);\n");
        code.push_str("    let mut out = 0u128;\n");
        code.push_str("    for _ in 0..repeat_count {\n");
        code.push_str("        out = (out << part_width) | masked;\n");
        code.push_str("    }\n");
        code.push_str("    out\n");
        code.push_str("}\n\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("fn wide_repeat_pattern(value: WideValue256, part_width: usize, repeat_count: usize) -> WideValue256 {\n");
        code.push_str("    if part_width == 0 || repeat_count == 0 { return wide_zero(); }\n");
        code.push_str("    let masked = wide_mask(value, part_width);\n");
        code.push_str("    let mut out = wide_zero();\n");
        code.push_str("    for _ in 0..repeat_count {\n");
        code.push_str("        out = wide_shift_left(out, part_width);\n");
        code.push_str("        out = wide_or(out, masked);\n");
        code.push_str("    }\n");
        code.push_str("    out\n");
        code.push_str("}\n\n");

        let inline_resets = include_tick_helpers && !self.async_resets.is_empty();
        let eval_name = if inline_resets { "evaluate_comb_inline" } else { "evaluate_inline" };
        let flat_assign_indices = &self.compiled_comb_assign_indices;
        // Compact CIRCT payloads already carry an explicit shared-expression
        // pool. Fine-grained chunking duplicates those expr-ref definitions
        // across helper functions and explodes the emitted Rust source for
        // large imports.
        //
        // Cores that need generated tick helpers still use the existing small
        // chunks. For very large plain cores, emit coarser chunks so rustc
        // does not have to optimize one giant evaluate function.
        if include_tick_helpers && flat_assign_indices.len() > CHUNKED_EVALUATE_ASSIGN_THRESHOLD {
            self.generate_chunked_evaluate_inline(
                &mut code,
                eval_name,
                flat_assign_indices,
                CHUNKED_EVALUATE_ASSIGNS_PER_FN,
            );
        } else if !include_tick_helpers
            && flat_assign_indices.len() > LARGE_NON_TICK_CHUNKED_EVALUATE_ASSIGN_THRESHOLD
        {
            self.generate_chunked_evaluate_inline(
                &mut code,
                eval_name,
                flat_assign_indices,
                LARGE_NON_TICK_CHUNKED_EVALUATE_ASSIGNS_PER_FN,
            );
        } else {
            // Generate evaluate function (inline for performance)
            code.push_str("/// Evaluate all combinational assignments (topologically sorted)\n");
            code.push_str("#[inline(always)]\n");
            code.push_str(&format!("pub unsafe fn {eval_name}(signals: &mut [u128], wide_hi: *const u64, overwide_ptrs: *const *const u64) {{\n"));
            code.push_str("    let s = signals.as_mut_ptr();\n");
            code.push_str("    let wh = wide_hi;\n");
            code.push_str("    let ow = overwide_ptrs;\n");

            // Cache frequently-used signals to reduce pointer loads in hot evaluate loop.
            // We cache:
            // - stable signals (not assigned by combinational assigns) when used many times
            // - combinational targets when used multiple times downstream
            let mut comb_use_counts: HashMap<usize, usize> = HashMap::new();
            for &assign_idx in flat_assign_indices {
                let Some(assign) = self.ir.assigns.get(assign_idx) else {
                    continue;
                };
                let deps = self.expr_dependencies(&assign.expr);
                for sig_idx in deps {
                    *comb_use_counts.entry(sig_idx).or_insert(0) += 1;
                }
            }
            let mut comb_targets: HashSet<usize> = HashSet::new();
            for &assign_idx in flat_assign_indices {
                let Some(assign) = self.ir.assigns.get(assign_idx) else {
                    continue;
                };
                if let Some(&idx) = self.name_to_idx.get(&assign.target) {
                    comb_targets.insert(idx);
                }
            }

            let stable_cache_threshold = 5usize;
            let max_stable_cached = 32usize;
            let max_target_cached = 128usize;

            let mut stable_cached: Vec<(usize, usize)> = comb_use_counts
                .iter()
                .filter_map(|(&idx, &count)| {
                    if count > stable_cache_threshold && !comb_targets.contains(&idx) {
                        Some((idx, count))
                    } else {
                        None
                    }
                })
                .collect();
            stable_cached.sort_by(|(a_idx, a_count), (b_idx, b_count)| {
                b_count.cmp(a_count).then(a_idx.cmp(b_idx))
            });
            stable_cached.truncate(max_stable_cached);

            let mut cached_targets: Vec<(usize, usize)> = comb_use_counts
                .iter()
                .filter_map(|(&idx, &count)| {
                    if count > 1 && comb_targets.contains(&idx) {
                        Some((idx, count))
                    } else {
                        None
                    }
                })
                .collect();
            cached_targets.sort_by(|(a_idx, a_count), (b_idx, b_count)| {
                b_count.cmp(a_count).then(a_idx.cmp(b_idx))
            });
            cached_targets.truncate(max_target_cached);
            let cached_target_set: HashSet<usize> = cached_targets.iter().map(|(idx, _)| *idx).collect();

            let mut comb_cache_names: HashMap<usize, String> = HashMap::new();
            let mut comb_cache_counter: usize = 0;
            for (idx, _count) in &stable_cached {
                let name = format!("c{}", comb_cache_counter);
                comb_cache_counter += 1;
                code.push_str(&format!("    let {} = {};\n", name, self.scalar_load("s", *idx)));
                comb_cache_names.insert(*idx, name);
            }
            if !stable_cached.is_empty() {
                code.push_str("\n");
            }

            let mut expr_state = ExprCodegenState::default();
            for &assign_idx in flat_assign_indices {
                let Some(assign) = self.ir.assigns.get(assign_idx) else {
                    continue;
                };
                if let Some(&idx) = self.name_to_idx.get(&assign.target) {
                    let width = self.widths.get(idx).copied().unwrap_or(64);
                    let expr_width = self.expr_width(&assign.expr);
                    let mut expr_lines = Vec::new();
                    if width > 128 {
                        let expr_code = self.expr_to_rust_wide_cached_emitting(
                            &assign.expr,
                            "s",
                            "wh",
                            "ow",
                            Some(&comb_cache_names),
                            &mut expr_state,
                            &mut expr_lines,
                        );
                        self.append_indented_lines(&mut code, "    ", &expr_lines);
                        code.push_str(&format!(
                            "    wide_store_signal(s, wh, {}, {}, {});\n",
                            idx, width, expr_code
                        ));
                        continue;
                    }
                    let expr_code = self.expr_to_rust_ptr_cached_emitting(
                        &assign.expr,
                        "s",
                        Some("wh"),
                        Some("ow"),
                        Some(&comb_cache_names),
                        &mut expr_state,
                        &mut expr_lines,
                    );
                    self.append_indented_lines(&mut code, "    ", &expr_lines);
                    if expr_width == width {
                        if cached_target_set.contains(&idx) {
                            let name = format!("c{}", comb_cache_counter);
                            comb_cache_counter += 1;
                            code.push_str(&format!("    let {} = {};\n", name, expr_code));
                            code.push_str(&format!("    *s.add({}) = {};\n", idx, name));
                            comb_cache_names.insert(idx, name);
                        } else {
                            code.push_str(&format!("    *s.add({}) = {};\n", idx, expr_code));
                        }
                    } else {
                        if cached_target_set.contains(&idx) {
                            let name = format!("c{}", comb_cache_counter);
                            comb_cache_counter += 1;
                            code.push_str(&format!(
                                "    let {} = ({}) & {};\n",
                                name,
                                expr_code,
                                Self::mask_const(width)
                            ));
                            code.push_str(&format!("    *s.add({}) = {};\n", idx, name));
                            comb_cache_names.insert(idx, name);
                        } else {
                            code.push_str(&format!(
                                "    *s.add({}) = ({}) & {};\n",
                                idx,
                                expr_code,
                                Self::mask_const(width)
                            ));
                        }
                    }
                }
            }

            code.push_str("}\n\n");
        }

        if inline_resets {
            self.generate_reset_evaluate(&mut code);
        }

        // Generate extern "C" wrapper for evaluate
        code.push_str("#[no_mangle]\n");
        code.push_str("pub unsafe extern \"C\" fn evaluate(signals: *mut u128, wide_hi: *const u64, overwide_ptrs: *const *const u64, len: usize) {\n");
        code.push_str("    let signals = std::slice::from_raw_parts_mut(signals, len);\n");
        code.push_str("    evaluate_inline(signals, wide_hi, overwide_ptrs);\n");
        code.push_str("}\n\n");

        if include_tick_helpers {
            self.generate_tick_function(&mut code);
        } else if self.has_compiled_samples() {
            code.push_str("#[no_mangle]\npub unsafe extern \"C\" fn sample_inputs(s: *mut u128, wh: *const u64, ow: *const *const u64, next: *mut u128) {\n");
            code.push_str(&format!(
                "    let next_regs = std::slice::from_raw_parts_mut(next, {});\n",
                self.seq_targets.len()
            ));
            code.push_str(&self.generate_register_samples(true));
            code.push_str("}\n\n");
        }

        code
    }

    // Batched runners call evaluate_inline directly between generated
    // clock edges. Mirror runtime_clock.rs here using the same groups.
    // Only scalar tick helpers reach this path.
    fn generate_reset_evaluate(&self, code: &mut String) {
        code.push_str("#[inline(always)]\npub unsafe fn evaluate_inline(signals: &mut [u128], wide_hi: *const u64, overwide_ptrs: *const *const u64) {\n");
        code.push_str("    const RESETS: &[(usize, u128, &[(usize, u128)])] = &[\n");
        for reset in &self.async_resets {
            let asserted = u128::from(!reset.active_low);
            code.push_str(&format!("        ({}, {asserted}, &[", reset.signal));
            for (target, value) in &reset.targets {
                code.push_str(&format!("({target}, {}),", value.low_u128()));
            }
            code.push_str("]),\n");
        }
        code.push_str(r#"    ];
    for pass in 0..=RESETS.len() {
        evaluate_comb_inline(signals, wide_hi, overwide_ptrs);
        if pass == RESETS.len() { break; }
        let mut active = [false; RESETS.len()];
        for (slot, &(control, level, _)) in RESETS.iter().enumerate() {
            active[slot] = signals[control] == level;
        }
        let mut changed = false;
        for (slot, &(_, _, targets)) in RESETS.iter().enumerate() {
            if !active[slot] { continue; }
            for &(target, value) in targets {
                changed |= signals[target] != value;
                signals[target] = value;
            }
        }
        if !changed { break; }
    }
}

"#);
    }

    fn generate_chunked_evaluate_inline(
        &self,
        code: &mut String,
        eval_name: &str,
        assign_indices: &[usize],
        assigns_per_fn: usize,
    ) {
        let chunk_count = assign_indices.chunks(assigns_per_fn).len();
        for (chunk_idx, chunk) in assign_indices.chunks(assigns_per_fn).enumerate() {
            code.push_str("/// Evaluate a chunk of combinational assignments\n");
            code.push_str("#[inline(never)]\n");
            code.push_str(&format!("unsafe fn evaluate_chunk_{}(s: *mut u128, wh: *const u64, ow: *const *const u64) {{\n", chunk_idx));
            let mut expr_state = ExprCodegenState::default();
            for &assign_idx in chunk {
                let assign = &self.ir.assigns[assign_idx];
                if let Some(&idx) = self.name_to_idx.get(&assign.target) {
                    self.generate_direct_assign_store(code, assign, idx, "s", Some("wh"), Some("ow"), &mut expr_state);
                }
            }
            code.push_str("}\n\n");
        }

        code.push_str("/// Evaluate all combinational assignments (topologically sorted)\n");
        code.push_str("#[inline(always)]\n");
        code.push_str(&format!("pub unsafe fn {eval_name}(signals: &mut [u128], wide_hi: *const u64, overwide_ptrs: *const *const u64) {{\n"));
        code.push_str("    let s = signals.as_mut_ptr();\n");
        code.push_str("    let wh = wide_hi;\n");
        code.push_str("    let ow = overwide_ptrs;\n");
        for chunk_idx in 0..chunk_count {
            code.push_str(&format!("    evaluate_chunk_{}(s, wh, ow);\n", chunk_idx));
        }
        code.push_str("}\n\n");
    }

    fn append_indented_lines(&self, code: &mut String, indent: &str, lines: &[String]) {
        for line in lines {
            code.push_str(indent);
            code.push_str(line);
            code.push('\n');
        }
    }

    fn generate_direct_assign_store(
        &self,
        code: &mut String,
        assign: &AssignDef,
        target_idx: usize,
        signals_ptr: &str,
        wide_words_ptr: Option<&str>,
        overwide_ptrs: Option<&str>,
        expr_state: &mut ExprCodegenState,
    ) {
        let width = self.widths.get(target_idx).copied().unwrap_or(64);
        if width > 128 {
            let mut expr_lines = Vec::new();
            let expr_code = self.expr_to_rust_wide_cached_emitting(
                &assign.expr,
                signals_ptr,
                wide_words_ptr.unwrap_or("wh"),
                overwide_ptrs.unwrap_or("ow"),
                None,
                expr_state,
                &mut expr_lines,
            );
            self.append_indented_lines(code, "    ", &expr_lines);
            code.push_str(&format!(
                "    wide_store_signal({}, {}, {}, {}, {});\n",
                signals_ptr,
                wide_words_ptr.unwrap_or("wh"),
                target_idx,
                width,
                expr_code
            ));
            return;
        }

        let expr_width = self.expr_width(&assign.expr);
        let mut expr_lines = Vec::new();
        let expr_code = self.expr_to_rust_ptr_emitting(
            &assign.expr,
            signals_ptr,
            wide_words_ptr,
            overwide_ptrs,
            expr_state,
            &mut expr_lines
        );
        self.append_indented_lines(code, "    ", &expr_lines);
        if expr_width == width {
            code.push_str(&format!("    *{}.add({}) = {};\n", signals_ptr, target_idx, expr_code));
        } else {
            code.push_str(&format!(
                "    *{}.add({}) = ({}) & {};\n",
                signals_ptr,
                target_idx,
                expr_code,
                Self::mask_const(width)
            ));
        }
    }

    fn emit_wide_expr_ref_value(
        &self,
        id: usize,
        signals_ptr: &str,
        wide_words_ptr: &str,
        overwide_ptrs: &str,
        cache: Option<&HashMap<usize, String>>,
        state: &mut ExprCodegenState,
        emitted_lines: &mut Vec<String>,
    ) -> String {
        if let Some(name) = state.wide_expr_ref_temps.get(&id) {
            return name.clone();
        }

        if state.emitting.contains(&id) {
            return "wide_zero()".to_string();
        }

        let Some(expr) = self.ir.exprs.get(id) else {
            return "wide_zero()".to_string();
        };

        state.emitting.insert(id);
        let expr_code = self.expr_to_rust_wide_cached_emitting(
            expr,
            signals_ptr,
            wide_words_ptr,
            overwide_ptrs,
            cache,
            state,
            emitted_lines,
        );
        state.emitting.remove(&id);

        let use_count = self.expr_ref_use_counts.get(id).copied().unwrap_or(0);
        if use_count <= 1 {
            return expr_code;
        }

        let var_name = format!("ew{}", id);
        emitted_lines.push(format!("let {} = {};", var_name, expr_code));
        state.wide_expr_ref_temps.insert(id, var_name.clone());
        var_name
    }

    fn emit_expr_ref_value(
        &self,
        id: usize,
        signals_ptr: &str,
        wide_words_ptr: Option<&str>,
        overwide_ptrs: Option<&str>,
        cache: Option<&HashMap<usize, String>>,
        state: &mut ExprCodegenState,
        emitted_lines: &mut Vec<String>,
    ) -> String {
        let var_name = format!("e{}", id);
        if state.emitted.contains(&id) {
            return var_name;
        }
        if state.emitting.contains(&id) {
            return "0u128".to_string();
        }

        let Some(expr) = self.ir.exprs.get(id) else {
            return "0u128".to_string();
        };

        state.emitting.insert(id);
        let expr_code = self.expr_to_rust_ptr_cached_emitting(
            expr,
            signals_ptr,
            wide_words_ptr,
            overwide_ptrs,
            cache,
            state,
            emitted_lines
        );
        state.emitting.remove(&id);

        let use_count = self.expr_ref_use_counts.get(id).copied().unwrap_or(0);
        let complexity = self.expr_ref_complexities.get(id).copied().unwrap_or(1);
        let width = self.expr_width(expr);
        let single_use_threshold = if width <= 1 {
            SINGLE_USE_EXPR_MATERIALIZE_COMPLEXITY_THRESHOLD_BIT1
        } else {
            SINGLE_USE_EXPR_MATERIALIZE_COMPLEXITY_THRESHOLD
        };
        let should_materialize_single_use =
            width <= SINGLE_USE_EXPR_MATERIALIZE_MAX_WIDTH && complexity > single_use_threshold;
        if use_count <= 1 && !should_materialize_single_use {
            expr_code
        } else {
            state.emitted.insert(id);
            emitted_lines.push(format!("let {} = {};", var_name, expr_code));
            var_name
        }
    }

    fn expr_to_rust_ptr_emitting(
        &self,
        expr: &ExprDef,
        signals_ptr: &str,
        wide_words_ptr: Option<&str>,
        overwide_ptrs: Option<&str>,
        state: &mut ExprCodegenState,
        emitted_lines: &mut Vec<String>,
    ) -> String {
        self.expr_to_rust_ptr_cached_emitting(
            expr,
            signals_ptr,
            wide_words_ptr,
            overwide_ptrs,
            None,
            state,
            emitted_lines
        )
    }

    // The ABI uses u128 slots even for one-bit wires. Tell the optimizer
    // which bits are live on both direct loads and cached input samples.
    fn scalar_load(&self, signals_ptr: &str, idx: usize) -> String {
        let mask = Self::mask_const(self.widths[idx]);
        format!("(*{signals_ptr}.add({idx}) & {mask})")
    }

    fn expr_to_rust_ptr_cached_emitting(
        &self,
        expr: &ExprDef,
        signals_ptr: &str,
        wide_words_ptr: Option<&str>,
        overwide_ptrs: Option<&str>,
        cache: Option<&HashMap<usize, String>>,
        state: &mut ExprCodegenState,
        emitted_lines: &mut Vec<String>,
        ) -> String {
        match expr {
            ExprDef::Signal { name, .. } => {
                let idx = self.name_to_idx.get(name).copied().unwrap_or(0);
                if let Some(cache) = cache {
                    if let Some(temp) = cache.get(&idx) {
                        return temp.clone();
                    }
                }
                self.scalar_load(signals_ptr, idx)
            }
            ExprDef::SignalIndex { idx, .. } => {
                if let Some(cache) = cache {
                    if let Some(temp) = cache.get(idx) {
                        return temp.clone();
                    }
                }
                self.scalar_load(signals_ptr, *idx)
            }
            ExprDef::Literal { value, width, parsed } => {
                let word = parsed.as_ref().map(RuntimeValue::low_u128)
                    .unwrap_or_else(|| RuntimeValue::from_signed_text(value, *width).low_u128());
                Self::value_const(word & Self::compute_mask(*width))
            }
            ExprDef::ExprRef { id, .. } => {
                self.emit_expr_ref_value(*id, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines)
            }
            ExprDef::UnaryOp { op, operand, width } => {
                let operand_code =
                    self.expr_to_rust_ptr_cached_emitting(operand, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                match op.as_str() {
                    "~" | "not" => format!("((!{}) & {})", operand_code, Self::mask_const(*width)),
                    "&" | "reduce_and" => {
                        let op_width = self.expr_width(operand);
                        let m = Self::mask_const(op_width);
                        format!("bool_to_u128(({} & {}) == {})", operand_code, m, m)
                    }
                    "|" | "reduce_or" => format!("bool_to_u128({} != 0)", operand_code),
                    "^" | "reduce_xor" => format!("(({}).count_ones() as u128 & 1u128)", operand_code),
                    _ => operand_code,
                }
            }
            ExprDef::BinaryOp { op, left, right, width } => {
                let l = self.expr_to_rust_ptr_cached_emitting(left, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                let r = self.expr_to_rust_ptr_cached_emitting(right, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                let m = Self::mask_const(*width);
                match op.as_str() {
                    "&" => format!("({} & {})", l, r),
                    "|" => format!("({} | {})", l, r),
                    "^" => format!("({} ^ {})", l, r),
                    "+" => format!("({}.wrapping_add({}) & {})", l, r, m),
                    "-" => format!("({}.wrapping_sub({}) & {})", l, r, m),
                    "*" => format!("({}.wrapping_mul({}) & {})", l, r, m),
                    "/" => format!("(if {} != 0 {{ {} / {} }} else {{ 0u128 }})", r, l, r),
                    "%" => format!("(if {} != 0 {{ {} % {} }} else {{ 0u128 }})", r, l, r),
                    // A shift by the word width must discard every bit. Clamp
                    // before narrowing the count so a huge count cannot wrap.
                    "<<" => format!("(({}).checked_shl(({}).min(128u128) as u32).unwrap_or(0) & {})", l, r, m),
                    ">>" => format!("({}).checked_shr(({}).min(128u128) as u32).unwrap_or(0)", l, r),
                    "==" => format!("bool_to_u128({} == {})", l, r),
                    "!=" => format!("bool_to_u128({} != {})", l, r),
                    "<" => format!("bool_to_u128({} < {})", l, r),
                    ">" => format!("bool_to_u128({} > {})", l, r),
                    "<=" | "le" => format!("bool_to_u128({} <= {})", l, r),
                    ">=" => format!("bool_to_u128({} >= {})", l, r),
                    _ => "0u128".to_string(),
                }
            }
            ExprDef::Mux { condition, when_true, when_false, width } => {
                let cond =
                    self.expr_to_rust_ptr_cached_emitting(condition, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                let t =
                    self.expr_to_rust_ptr_cached_emitting(when_true, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                let f =
                    self.expr_to_rust_ptr_cached_emitting(when_false, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                format!("mux_u128({}, {}, {}, {})", cond, t, f, Self::mask_const(*width))
            }
            ExprDef::Slice { base, low, width, .. } => {
                let base_width = self.expr_width(base);
                if base_width > 256 {
                    match self.resolve_expr(base) {
                        ExprDef::Signal { name, .. } => {
                            let idx = self.name_to_idx.get(name).copied().unwrap_or(0);
                            format!(
                                "overwide_signal_slice_u128({}, {}, {}, {}, {})",
                                signals_ptr,
                                overwide_ptrs.unwrap_or("ow"),
                                idx,
                                low,
                                width
                            )
                        }
                        ExprDef::SignalIndex { idx, .. } => {
                            format!(
                                "overwide_signal_slice_u128({}, {}, {}, {}, {})",
                                signals_ptr,
                                overwide_ptrs.unwrap_or("ow"),
                                idx,
                                low,
                                width
                            )
                        }
                        _ => "0u128".to_string(),
                    }
                } else if base_width > 128 {
                    match self.resolve_expr(base) {
                        ExprDef::Signal { name, .. } => {
                            let idx = self.name_to_idx.get(name).copied().unwrap_or(0);
                            state.cached_wide_signal_slice(
                                idx,
                                *low,
                                *width,
                                signals_ptr,
                                wide_words_ptr.unwrap_or("wh"),
                                emitted_lines,
                            )
                        }
                        ExprDef::SignalIndex { idx, .. } => state.cached_wide_signal_slice(
                            *idx,
                            *low,
                            *width,
                            signals_ptr,
                            wide_words_ptr.unwrap_or("wh"),
                            emitted_lines,
                        ),
                        _ => {
                            let wide_base = self.expr_to_rust_wide_cached_emitting(
                                base,
                                signals_ptr,
                                wide_words_ptr.unwrap_or("wh"),
                                overwide_ptrs.unwrap_or("ow"),
                                cache,
                                state,
                                emitted_lines,
                            );
                            format!("wide_slice_u128({}, {}, {})", wide_base, low, width)
                        }
                    }
                } else if *low >= 128 {
                    "0u128".to_string()
                } else {
                    match self.resolve_expr(base) {
                        ExprDef::Signal { name, .. } => {
                            let idx = self.name_to_idx.get(name).copied().unwrap_or(0);
                            if let Some(cache) = cache {
                                if let Some(temp) = cache.get(&idx) {
                                    format!("slice_u128({}, {}, {})", temp, low, width)
                                } else {
                                    format!("signal_slice_u128({}, {}, {}, {})", signals_ptr, idx, low, width)
                                }
                            } else {
                                format!("signal_slice_u128({}, {}, {}, {})", signals_ptr, idx, low, width)
                            }
                        }
                        ExprDef::SignalIndex { idx, .. } => {
                            if let Some(cache) = cache {
                                if let Some(temp) = cache.get(idx) {
                                    format!("slice_u128({}, {}, {})", temp, low, width)
                                } else {
                                    format!("signal_slice_u128({}, {}, {}, {})", signals_ptr, idx, low, width)
                                }
                            } else {
                                format!("signal_slice_u128({}, {}, {}, {})", signals_ptr, idx, low, width)
                            }
                        }
                        _ => {
                            let base_code = self.expr_to_rust_ptr_cached_emitting(
                                base,
                                signals_ptr,
                                wide_words_ptr,
                                overwide_ptrs,
                                cache,
                                state,
                                emitted_lines,
                            );
                            format!("slice_u128({}, {}, {})", base_code, low, width)
                        }
                    }
                }
            }
            ExprDef::Concat { parts, width } => {
                if let Some((repeat_part, part_width, repeat_count)) =
                    self.repeated_concat_part(parts, *width)
                {
                    let part_code = self.expr_to_rust_ptr_cached_emitting(
                        repeat_part,
                        signals_ptr,
                        wide_words_ptr,
                        overwide_ptrs,
                        cache,
                        state,
                        emitted_lines,
                    );
                    return format!(
                        "(repeat_pattern_u128(({} & {}), {}, {}) & {})",
                        part_code,
                        Self::mask_const(part_width),
                        part_width,
                        repeat_count,
                        Self::mask_const(*width)
                    );
                }

                if parts.len() >= LARGE_NARROW_CONCAT_PART_THRESHOLD {
                    let temp_name = state.fresh_temp("concat");
                    emitted_lines.push(format!("let mut {} = 0u128;", temp_name));
                    let mut shift = 0usize;
                    for part in parts.iter().rev() {
                        let part_width = self.expr_width(part);
                        if part_width == 0 {
                            continue;
                        }
                        if shift >= 128 {
                            shift += part_width;
                            continue;
                        }
                        let part_code = self.expr_to_rust_ptr_cached_emitting(
                            part,
                            signals_ptr,
                            wide_words_ptr,
                            overwide_ptrs,
                            cache,
                            state,
                            emitted_lines,
                        );
                        if shift > 0 {
                            emitted_lines.push(format!(
                                "{} |= ({} & {}) << {};",
                                temp_name,
                                part_code,
                                Self::mask_const(part_width),
                                shift
                            ));
                        } else {
                            emitted_lines.push(format!(
                                "{} |= {} & {};",
                                temp_name,
                                part_code,
                                Self::mask_const(part_width)
                            ));
                        }
                        shift += part_width;
                    }
                    emitted_lines.push(format!(
                        "{} &= {};",
                        temp_name,
                        Self::mask_const(*width)
                    ));
                    return temp_name;
                }

                let mut result = String::from("((");
                let mut shift = 0usize;
                let mut first = true;
                for part in parts.iter().rev() {
                    let part_code =
                        self.expr_to_rust_ptr_cached_emitting(part, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                    let part_width = self.expr_width(part);
                    if shift >= 128 {
                        shift += part_width;
                        continue;
                    }
                    if !first {
                        result.push_str(" | ");
                    }
                    first = false;
                    if shift > 0 {
                        result.push_str(&format!("(({} & {}) << {})", part_code, Self::mask_const(part_width), shift));
                    } else {
                        result.push_str(&format!("({} & {})", part_code, Self::mask_const(part_width)));
                    }
                    shift += part_width;
                }
                result.push_str(&format!(") & {})", Self::mask_const(*width)));
                result
            }
            ExprDef::Resize { expr, width } => {
                let expr_code = self.expr_to_rust_ptr_cached_emitting(expr, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                format!("({} & {})", expr_code, Self::mask_const(*width))
            }
            ExprDef::MemRead { memory, addr, width } => {
                let Some(&mem_idx) = self.memory_name_to_idx.get(memory) else {
                    return "0u128".into();
                };
                let range = &self.memory_ranges[mem_idx];
                if range.is_empty() {
                    return "0u128".into();
                }
                let addr_code = self.expr_to_rust_ptr_cached_emitting(addr, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines);
                format!("(*{signals_ptr}.add({} + (({addr_code}) as usize) % {}) & {})",
                        range.start, range.len(), Self::mask_const(*width))
            }
        }
    }

    fn wide_literal_const(&self, value: &str, width: usize) -> String {
        let runtime_value = RuntimeValue::from_signed_text(value, width);
        format!(
            "WideValue256 {{ words: [0x{:X}u64, 0x{:X}u64, 0x{:X}u64, 0x{:X}u64] }}",
            runtime_value.word(width, 0),
            runtime_value.word(width, 1),
            runtime_value.word(width, 2),
            runtime_value.word(width, 3)
        )
    }

    fn expr_to_rust_wide_cached_emitting(
        &self,
        expr: &ExprDef,
        signals_ptr: &str,
        wide_words_ptr: &str,
        overwide_ptrs: &str,
        cache: Option<&HashMap<usize, String>>,
        state: &mut ExprCodegenState,
        emitted_lines: &mut Vec<String>,
    ) -> String {
        match expr {
            ExprDef::Signal { name, width } => {
                let idx = self.name_to_idx.get(name).copied().unwrap_or(0);
                if *width <= 128 {
                    format!("wide_from_u128(*{}.add({}))", signals_ptr, idx)
                } else {
                    state.cached_wide_signal_load(idx, signals_ptr, wide_words_ptr, emitted_lines)
                }
            }
            ExprDef::SignalIndex { idx, width } => {
                if *width <= 128 {
                    format!("wide_from_u128(*{}.add({}))", signals_ptr, idx)
                } else {
                    state.cached_wide_signal_load(*idx, signals_ptr, wide_words_ptr, emitted_lines)
                }
            }
            ExprDef::Literal { value, width, .. } => self.wide_literal_const(value, *width),
            ExprDef::ExprRef { id, .. } => self.emit_wide_expr_ref_value(
                *id,
                signals_ptr,
                wide_words_ptr,
                overwide_ptrs,
                cache,
                state,
                emitted_lines,
            ),
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                width,
            } => {
                let cond = self.expr_to_rust_ptr_cached_emitting(
                    condition,
                    signals_ptr,
                    Some(wide_words_ptr),
                    Some(overwide_ptrs),
                    cache,
                    state,
                    emitted_lines,
                );
                let when_true_code = self.expr_to_rust_wide_cached_emitting(
                    when_true,
                    signals_ptr,
                    wide_words_ptr,
                    overwide_ptrs,
                    cache,
                    state,
                    emitted_lines,
                );
                let when_false_code = self.expr_to_rust_wide_cached_emitting(
                    when_false,
                    signals_ptr,
                    wide_words_ptr,
                    overwide_ptrs,
                    cache,
                    state,
                    emitted_lines,
                );
                let temp = state.fresh_temp("wide_mux");
                emitted_lines.push(format!(
                    "let {} = wide_mask(if {} != 0 {{ {} }} else {{ {} }}, {});",
                    temp, cond, when_true_code, when_false_code, width
                ));
                temp
            }
            ExprDef::Concat { parts, width } => {
                if let Some((repeat_part, part_width, repeat_count)) =
                    self.repeated_concat_part(parts, *width)
                {
                    let part_code = if part_width > 128 {
                        self.expr_to_rust_wide_cached_emitting(
                            repeat_part,
                            signals_ptr,
                            wide_words_ptr,
                            overwide_ptrs,
                            cache,
                            state,
                            emitted_lines,
                        )
                    } else {
                        let narrow_part = self.expr_to_rust_ptr_cached_emitting(
                            repeat_part,
                            signals_ptr,
                            Some(wide_words_ptr),
                            Some(overwide_ptrs),
                            cache,
                            state,
                            emitted_lines,
                        );
                        format!(
                            "wide_from_u128(({}) & {})",
                            narrow_part,
                            Self::mask_const(part_width)
                        )
                    };
                    let temp = state.fresh_temp("wide_repeat");
                    emitted_lines.push(format!(
                        "let {} = wide_mask(wide_repeat_pattern({}, {}, {}), {});",
                        temp, part_code, part_width, repeat_count, width
                    ));
                    return temp;
                }

                let temp = state.fresh_temp("wide_concat");
                emitted_lines.push(format!("let mut {} = wide_zero();", temp));
                for part in parts {
                    let part_width = self.expr_width(part);
                    let part_code = if part_width > 128 {
                        self.expr_to_rust_wide_cached_emitting(
                            part,
                            signals_ptr,
                            wide_words_ptr,
                            overwide_ptrs,
                            cache,
                            state,
                            emitted_lines,
                        )
                    } else {
                        let narrow_part = self.expr_to_rust_ptr_cached_emitting(
                            part,
                            signals_ptr,
                            Some(wide_words_ptr),
                            Some(overwide_ptrs),
                            cache,
                            state,
                            emitted_lines,
                        );
                        format!("wide_from_u128(({}) & {})", narrow_part, Self::mask_const(part_width))
                    };
                    emitted_lines.push(format!(
                        "{} = wide_shift_left({}, {});",
                        temp, temp, part_width
                    ));
                    emitted_lines.push(format!(
                        "{} = wide_or({}, wide_mask({}, {}));",
                        temp, temp, part_code, part_width
                    ));
                }
                emitted_lines.push(format!("{} = wide_mask({}, {});", temp, temp, width));
                temp
            }
            ExprDef::BinaryOp { op, left, right, width } => {
                let temp = state.fresh_temp("wide_bin");
                if matches!(op.as_str(), "<<" | ">>") {
                    let lhs = self.expr_to_rust_wide_cached_emitting(
                        left,
                        signals_ptr,
                        wide_words_ptr,
                        overwide_ptrs,
                        cache,
                        state,
                        emitted_lines,
                    );
                    let count = if self.expr_width(right) > 128 {
                        let rhs = self.expr_to_rust_wide_cached_emitting(
                            right, signals_ptr, wide_words_ptr, overwide_ptrs, cache, state, emitted_lines,
                        );
                        // Inspect all limbs before converting to a native index.
                        // The shift helpers return zero for counts >= 256.
                        format!(
                            "{{ let [n, a, b, c] = ({}).words; if a | b | c != 0 {{ 256 }} else {{ n.min(256) as usize }} }}",
                            rhs
                        )
                    } else {
                        let rhs = self.expr_to_rust_ptr_cached_emitting(
                            right, signals_ptr, Some(wide_words_ptr), Some(overwide_ptrs), cache, state, emitted_lines,
                        );
                        format!("({}).min(256u128) as usize", rhs)
                    };
                    let helper = if op.as_str() == "<<" { "wide_shift_left" } else { "wide_shift_right" };
                    emitted_lines.push(format!(
                        "let {} = wide_mask({}({}, {}), {});",
                        temp, helper, lhs, count, width
                    ));
                } else {
                    let lhs = self.expr_to_rust_wide_cached_emitting(
                        left,
                        signals_ptr,
                        wide_words_ptr,
                        overwide_ptrs,
                        cache,
                        state,
                        emitted_lines,
                    );
                    let rhs = self.expr_to_rust_wide_cached_emitting(
                        right,
                        signals_ptr,
                        wide_words_ptr,
                        overwide_ptrs,
                        cache,
                        state,
                        emitted_lines,
                    );
                    let helper = match op.as_str() {
                        "|" => "wide_or",
                        "&" => "wide_and",
                        "^" => "wide_xor",
                        _ => "wide_zero",
                    };
                    if helper == "wide_zero" {
                        emitted_lines.push(format!("let {} = wide_zero();", temp));
                    } else {
                        emitted_lines.push(format!(
                            "let {} = wide_mask({}({}, {}), {});",
                            temp, helper, lhs, rhs, width
                        ));
                    }
                }
                temp
            }
            ExprDef::Resize { expr, width } => {
                let inner = if self.expr_width(expr) > 128 {
                    self.expr_to_rust_wide_cached_emitting(
                        expr,
                        signals_ptr,
                        wide_words_ptr,
                        overwide_ptrs,
                        cache,
                        state,
                        emitted_lines,
                    )
                } else {
                    let narrow = self.expr_to_rust_ptr_cached_emitting(
                        expr,
                        signals_ptr,
                        Some(wide_words_ptr),
                        Some(overwide_ptrs),
                        cache,
                        state,
                        emitted_lines,
                    );
                    format!("wide_from_u128({})", narrow)
                };
                let temp = state.fresh_temp("wide_resize");
                emitted_lines.push(format!("let {} = wide_mask({}, {});", temp, inner, width));
                temp
            }
            ExprDef::Slice { base, low, width, .. } => {
                let base_code = self.expr_to_rust_wide_cached_emitting(
                    base,
                    signals_ptr,
                    wide_words_ptr,
                    overwide_ptrs,
                    cache,
                    state,
                    emitted_lines,
                );
                let temp = state.fresh_temp("wide_slice");
                emitted_lines.push(format!(
                    "let {} = wide_slice({}, {}, {});",
                    temp, base_code, low, width
                ));
                temp
            }
            ExprDef::UnaryOp { op, operand, width } => {
                let operand_code = if self.expr_width(operand) > 128 {
                    self.expr_to_rust_wide_cached_emitting(
                        operand,
                        signals_ptr,
                        wide_words_ptr,
                        overwide_ptrs,
                        cache,
                        state,
                        emitted_lines,
                    )
                } else {
                    let narrow = self.expr_to_rust_ptr_cached_emitting(
                        operand,
                        signals_ptr,
                        Some(wide_words_ptr),
                        Some(overwide_ptrs),
                        cache,
                        state,
                        emitted_lines,
                    );
                    format!("wide_from_u128({})", narrow)
                };
                let temp = state.fresh_temp("wide_unary");
                let value = if matches!(op.as_str(), "~" | "not") {
                    format!("wide_xor({}, {})", operand_code, self.wide_literal_const("-1", *width))
                } else {
                    operand_code
                };
                emitted_lines.push(format!("let {} = wide_mask({}, {});", temp, value, width));
                temp
            }
            ExprDef::MemRead { .. } => "wide_zero()".to_string(),
        }
    }

    pub fn has_compiled_samples(&self) -> bool {
        self.compiled_samples.iter().any(|&compiled| compiled)
    }

    // The inline tick samples the whole model. The scheduled sampler
    // leaves unsupported expressions and wide destinations to the host.
    fn generate_register_samples(&self, scheduled: bool) -> String {
        let slots: Vec<_> = self.seq_exprs.iter().enumerate()
            .filter(|(seq, _)| !scheduled || self.compiled_samples[*seq])
            .map(|(seq, &(process, stmt))| (seq, &self.ir.processes[process].statements[stmt].expr))
            .collect();
        if !scheduled || slots.len() <= SCHEDULED_SAMPLES_PER_FN {
            return self.generate_sample_block(&slots, scheduled);
        }

        // Keep the optimizer's working set bounded on large imported designs.
        // Every helper reads the same pre-edge signals. Only next_regs changes,
        // and its original slot numbers include holes sampled by the host.
        let mut code = String::new();
        for (i, chunk) in slots.chunks(SCHEDULED_SAMPLES_PER_FN).enumerate() {
            code.push_str("    #[inline(never)]\n");
            code.push_str(&format!(
                "    unsafe fn sample_chunk_{i}(s: *mut u128, wh: *const u64, ow: *const *const u64, next_regs: &mut [u128]) {{\n"
            ));
            code.push_str(&self.generate_sample_block(chunk, true));
            code.push_str(&format!("    }}\n    sample_chunk_{i}(s, wh, ow, next_regs);\n"));
        }
        code
    }

    fn generate_sample_block(&self, slots: &[(usize, &ExprDef)], scheduled: bool) -> String {
        let mut seq_use_counts: HashMap<usize, usize> = HashMap::new();
        for &(_, expr) in slots {
            for sig_idx in self.expr_dependencies(expr) {
                *seq_use_counts.entry(sig_idx).or_insert(0) += 1;
            }
        }
        let mut seq_cached: Vec<usize> = seq_use_counts
            .iter()
            .filter_map(|(&sig_idx, &count)| if count > 1 { Some(sig_idx) } else { None })
            .collect();
        seq_cached.sort_unstable();

        let mut seq_cache_names: HashMap<usize, String> = HashMap::new();
        let mut seq_sample_code = String::new();
        for (i, sig_idx) in seq_cached.iter().enumerate() {
            let name = format!("r{}", i);
            seq_sample_code.push_str(&format!("    let {} = {};\n", name, self.scalar_load("s", *sig_idx)));
            seq_cache_names.insert(*sig_idx, name);
        }

        let mut state = ExprCodegenState::default();
        for &(seq, expr) in slots {
            let width = self.widths[self.seq_targets[seq]];
            let mut lines = Vec::new();
            let mut value = self.expr_to_rust_ptr_cached_emitting(
                expr,
                "s",
                scheduled.then_some("wh"),
                scheduled.then_some("ow"),
                Some(&seq_cache_names),
                &mut state,
                &mut lines,
            );
            self.append_indented_lines(&mut seq_sample_code, "    ", &lines);
            if self.expr_width(expr) != width {
                value = format!("({value}) & {}", Self::mask_const(width));
            }
            seq_sample_code.push_str(&format!("    next_regs[{seq}] = {value};\n"));
        }
        seq_sample_code
    }

    fn generate_tick_function(&self, code: &mut String) {
        let clock_indices: Vec<usize> = self.clock_indices.clone();
        let num_clocks = clock_indices.len().max(1);
        let num_regs = self.seq_targets.len();

        let seq_sample_code = self.generate_register_samples(false);
        let mut seq_apply_code = String::new();
        for (i, &target_idx) in self.seq_targets.iter().enumerate() {
            seq_apply_code.push_str(&format!("    *s.add({}) = next_regs[{}];\n", target_idx, i));
        }

        let mut write_port_code = String::new();
        let mut commit_write_code = String::new();
        for (wp_idx, wp) in self.ir.write_ports.iter().enumerate() {
            let Some(&memory_idx) = self.memory_name_to_idx.get(&wp.memory) else {
                continue;
            };
            let Some(&clock_idx) = self.name_to_idx.get(&wp.clock) else {
                continue;
            };
            let Some(memory) = self.ir.memories.get(memory_idx) else {
                continue;
            };
            if memory.depth == 0 {
                continue;
            }

            let mut port_expr_state = ExprCodegenState::default();
            let mut enable_lines = Vec::new();
            let enable_code = self.expr_to_rust_ptr_emitting(&wp.enable, "s", None, None, &mut port_expr_state, &mut enable_lines);
            let mut data_lines = Vec::new();
            let addr_code = self.expr_to_rust_ptr_emitting(&wp.addr, "s", None, None, &mut port_expr_state, &mut data_lines);
            let data_code = self.expr_to_rust_ptr_emitting(&wp.data, "s", None, None, &mut port_expr_state, &mut data_lines);
            let clock_slot = clock_indices.binary_search(&clock_idx).expect("memory clock");
            write_port_code.push_str(&format!(
                "    let mut pending_{wp_idx} = None;\n    if previous[{clock_slot}] == 0 && *s.add({clock_idx}) == 1 {{\n"
            ));
            self.append_indented_lines(&mut write_port_code, "        ", &enable_lines);
            write_port_code.push_str(&format!("        if (({}) & 1) != 0 {{\n", enable_code));
            self.append_indented_lines(&mut write_port_code, "            ", &data_lines);
            write_port_code.push_str(&format!(
                "            let wp_addr_{} = (({}) as usize) % {};\n",
                wp_idx, addr_code, memory.depth
            ));
            write_port_code.push_str(&format!(
                "            let wp_data_{} = ({}) & {};\n",
                wp_idx,
                data_code,
                Self::mask_const(memory.width)
            ));
            // Every data/address expression sees the pre-edge memory.
            write_port_code.push_str(&format!(
                "            pending_{wp_idx} = Some((wp_addr_{wp_idx}, wp_data_{wp_idx}));\n"
            ));
            commit_write_code.push_str(&format!(
                "    if let Some((addr, data)) = pending_{wp_idx} {{ *s.add({} + addr) = data; }}\n",
                self.memory_ranges[memory_idx].start
            ));
            write_port_code.push_str("        }\n");
            write_port_code.push_str("    }\n");
        }

        // Let rustc share the sampler across the settled, edge-triggered and
        // batched tick paths. Forcing a copy into each loop is expensive on CPUs.
        code.push_str("/// Sample next values for all sequential targets\n");
        code.push_str(&format!(
            "pub unsafe fn sample_next_regs_inline(signals: &mut [u128], next_regs: &mut [u128; {}]) {{\n",
            num_regs.max(1)
        ));
        code.push_str("    let s = signals.as_mut_ptr();\n");
        code.push_str(&seq_sample_code);
        code.push_str("}\n\n");

        code.push_str("/// Apply sampled sequential values to target registers\n");
        code.push_str("#[inline(always)]\n");
        code.push_str(&format!(
            "pub unsafe fn apply_next_regs_inline(signals: &mut [u128], next_regs: &[u128; {}]) {{\n",
            num_regs.max(1)
        ));
        code.push_str("    let s = signals.as_mut_ptr();\n");
        code.push_str(&seq_apply_code);
        code.push_str("}\n\n");

        code.push_str("/// Commit synchronous writes on rising edges only.\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("pub unsafe fn apply_write_ports_inline(signals: &mut [u128], previous: &[u128]) {\n");
        code.push_str("    let s = signals.as_mut_ptr();\n");
        code.push_str(&write_port_code);
        code.push_str(&commit_write_code);
        code.push_str("}\n\n");

        code.push_str("/// Forced-edge tick for specialized batched runners.\n");
        code.push_str("/// Evaluates combinational logic, samples sequential inputs, and applies all\n");
        code.push_str("/// sequential updates unconditionally (one edge per call).\n");
        code.push_str("#[inline(always)]\n");
        code.push_str(&format!(
            "pub unsafe fn tick_forced_inline(signals: &mut [u128], next_regs: &mut [u128; {}]) {{\n",
            num_regs.max(1)
        ));
        code.push_str("    evaluate_inline(signals, std::ptr::null(), std::ptr::null());\n");
        code.push_str("    sample_next_regs_inline(signals, next_regs);\n");
        code.push_str(&format!("    apply_write_ports_inline(signals, &[0; {num_clocks}]);\n"));
        code.push_str("    apply_next_regs_inline(signals, next_regs);\n");
        code.push_str("    evaluate_inline(signals, std::ptr::null(), std::ptr::null());\n");
        code.push_str("}\n\n");

        code.push_str("/// Drive a specific clock low and evaluate combinational logic.\n");
        code.push_str("/// Reusable falling-edge helper for extension batched loops.\n");
        code.push_str("#[inline(always)]\n");
        code.push_str("pub unsafe fn drive_clock_low_inline(signals: &mut [u128], clk_idx: usize) {\n");
        code.push_str("    let s = signals.as_mut_ptr();\n");
        code.push_str("    *s.add(clk_idx) = 0;\n");
        code.push_str("    evaluate_inline(signals, std::ptr::null(), std::ptr::null());\n");
        code.push_str("}\n\n");

        code.push_str("/// Drive a specific clock high and execute edge-triggered updates.\n");
        code.push_str("/// Reusable rising-edge helper for extension batched loops using generic tick.\n");
        code.push_str("#[inline(always)]\n");
        code.push_str(&format!(
            "pub unsafe fn drive_clock_high_tick_inline(signals: &mut [u128], clk_idx: usize, old_clocks: &mut [u128; {}], next_regs: &mut [u128; {}]) {{\n",
            num_clocks,
            num_regs.max(1)
        ));
        code.push_str("    let s = signals.as_mut_ptr();\n");
        for (domain_idx, &clk_idx_domain) in clock_indices.iter().enumerate() {
            code.push_str(&format!("    old_clocks[{}] = *s.add({});\n", domain_idx, clk_idx_domain));
        }
        code.push_str("    *s.add(clk_idx) = 1;\n");
        code.push_str("    tick_inline(signals, old_clocks, next_regs);\n");
        code.push_str("}\n\n");

        code.push_str("/// Emit one full forced pulse: high edge update, then return low.\n");
        code.push_str("/// Reusable helper for single-clock forced stepping loops.\n");
        code.push_str("#[inline(always)]\n");
        code.push_str(&format!(
            "pub unsafe fn pulse_clock_forced_inline(signals: &mut [u128], clk_idx: usize, next_regs: &mut [u128; {}]) {{\n",
            num_regs.max(1)
        ));
        code.push_str("    let s = signals.as_mut_ptr();\n");
        code.push_str("    *s.add(clk_idx) = 1;\n");
        code.push_str("    tick_forced_inline(signals, next_regs);\n");
        code.push_str("    *s.add(clk_idx) = 0;\n");
        code.push_str("    evaluate_inline(signals, std::ptr::null(), std::ptr::null());\n");
        code.push_str("}\n\n");

        code.push_str("/// Combined tick: evaluate + edge-triggered register update\n");
        code.push_str("/// Uses old_clocks (set by caller) for edge detection, not current signal values.\n");
        code.push_str("/// This allows the caller to control exactly what \"previous\" clock state means.\n");
        code.push_str("#[inline(always)]\n");
        code.push_str(&format!("pub unsafe fn tick_inline(signals: &mut [u128], old_clocks: &mut [u128; {}], next_regs: &mut [u128; {}]) {{\n",
                               num_clocks, num_regs.max(1)));
        code.push_str("    let s = signals.as_mut_ptr();\n");

        // Mirror common/runtime_clock.rs. Sample all inputs before committing
        // stores and follow derived edges until the design is settled.
        code.push_str("    let mut previous = *old_clocks;\n");
        code.push_str("    for _ in 0..10 {\n");
        code.push_str("        evaluate_inline(signals, std::ptr::null(), std::ptr::null());\n");
        for (slot, &clock) in clock_indices.iter().enumerate() {
            code.push_str(&format!("        let rising_{slot} = previous[{slot}] == 0 && *s.add({clock}) == 1;\n"));
        }
        code.push_str("        if !(false");
        for slot in 0..clock_indices.len() {
            code.push_str(&format!(" || rising_{slot}"));
        }
        code.push_str(") { return; }\n");
        code.push_str("        sample_next_regs_inline(signals, next_regs);\n");
        code.push_str("        apply_write_ports_inline(signals, &previous);\n");
        for (slot, targets) in self.clock_domain_assigns.iter().enumerate() {
            code.push_str(&format!("        if rising_{slot} {{\n            previous[{slot}] = 1;\n"));
            for &(seq, target) in targets {
                code.push_str(&format!("            *s.add({target}) = next_regs[{seq}];\n"));
            }
            code.push_str("        }\n");
        }
        code.push_str("    }\n");
        code.push_str("    evaluate_inline(signals, std::ptr::null(), std::ptr::null());\n}\n\n");

        // Generate extern "C" wrapper
        // This wrapper updates old_clocks AFTER tick_inline for the regular tick() path
        // (MOS6502 extension calls tick_inline directly and manages old_clocks itself)
        code.push_str("#[no_mangle]\n");
        code.push_str(&format!("pub unsafe extern \"C\" fn tick(signals: *mut u128, len: usize, old_clocks: *mut u128, next_regs: *mut u128, settled: bool) {{\n"));
        code.push_str("    let signals = std::slice::from_raw_parts_mut(signals, len);\n");
        code.push_str(&format!("    let old_clocks = &mut *(old_clocks as *mut [u128; {}]);\n", num_clocks));
        code.push_str(&format!("    let next_regs = &mut *(next_regs as *mut [u128; {}]);\n", num_regs.max(1)));
        code.push_str("    if settled {\n");
        code.push_str("        sample_next_regs_inline(signals, next_regs);\n");
        code.push_str("        apply_write_ports_inline(signals, old_clocks);\n");
        code.push_str("        apply_next_regs_inline(signals, next_regs);\n");
        code.push_str("    } else {\n");
        code.push_str("        tick_inline(signals, old_clocks, next_regs);\n");
        code.push_str("    }\n");

        // Update old_clocks to current clock signal values for next tick() call
        for (domain_idx, &clk_idx) in clock_indices.iter().enumerate() {
            code.push_str(&format!("    old_clocks[{}] = *signals.get_unchecked({});\n", domain_idx, clk_idx));
        }

        code.push_str("}\n");

    }

    // ========================================================================
    // Compilation
    // ========================================================================

    pub fn compile_code(&mut self, code: &str) -> Result<bool, String> {
        #[cfg(feature = "aot")]
        {
            let _ = code;
            self.compiled = true;
            return Ok(true);
        }

        #[cfg(not(feature = "aot"))]
        {
        let (opt_level, codegen_units, target_cpu) = Self::rustc_profile_for_generated_code(code);
        // Compute hash for caching
        let code_hash = {
            let mut hash: u64 = 0xcbf29ce484222325;
            let cache_profile = format!(
                "opt={};cgu={};cpu={}",
                opt_level,
                codegen_units,
                target_cpu
            );
            for byte in cache_profile.bytes() {
                hash ^= byte as u64;
                hash = hash.wrapping_mul(0x100000001b3);
            }
            for byte in code.bytes() {
                hash ^= byte as u64;
                hash = hash.wrapping_mul(0x100000001b3);
            }
            hash
        };

        // Cache paths
        let cache_dir = std::env::temp_dir().join("rhdl_cache");
        let _ = fs::create_dir_all(&cache_dir);

        let lib_ext = if cfg!(target_os = "macos") {
            "dylib"
        } else if cfg!(target_os = "windows") {
            "dll"
        } else {
            "so"
        };
        let lib_name = format!("rhdl_ir_{:016x}.{}", code_hash, lib_ext);
        let lib_path = cache_dir.join(&lib_name);

        // Use process-unique temp filenames to avoid cross-process clobbering
        // when multiple test workers compile the same hash concurrently.
        let (pid, ts) = {
            let pid = std::process::id();
            let ts = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            (pid, ts)
        };
        let unique = format!("{}_{}", pid, ts);
        let crate_name = format!("rhdl_ir_{:016x}_{}", code_hash, unique);
        let tmp_lib_path = cache_dir.join(format!("rhdl_ir_{:016x}.{}.{}", code_hash, unique, lib_ext));
        let tmp_src_path = cache_dir.join(format!("rhdl_ir_{:016x}.{}.rs", code_hash, unique));

        // Check cache
        if lib_path.exists() {
            unsafe {
                let lib = libloading::Library::new(&lib_path).map_err(|e| e.to_string())?;
                self.bind_compiled_library(lib)?;
            }
            self.compiled = true;
            self.shed_compiled_ir_state();
            return Ok(true);
        }

        // Write source and compile into a unique temporary output file.
        fs::write(&tmp_src_path, code).map_err(|e| e.to_string())?;
        let opt_level_flag = format!("opt-level={}", opt_level);
        let codegen_units_flag = format!("codegen-units={}", codegen_units);
        let target_cpu_flag = format!("target-cpu={}", target_cpu);

        let output = Command::new("rustc")
            .args(&[
                "--crate-type=cdylib",
                "--crate-name",
                crate_name.as_str(),
                // The SPARC64 integration cores are compiled once and then
                // run for millions of cycles, so favor steady-state runtime
                // throughput over minimum cold compile latency.
                "-C", opt_level_flag.as_str(),
                "-C", "debuginfo=0",
                "-C", "embed-bitcode=no",
                "-C", "panic=abort",
                "-C", codegen_units_flag.as_str(),
                "-C", target_cpu_flag.as_str(),
                "-A", "warnings",
                "-o",
                tmp_lib_path.to_str().unwrap(),
                tmp_src_path.to_str().unwrap(),
            ])
            .output()
            .map_err(|e| e.to_string())?;

        let _ = fs::remove_file(&tmp_src_path);

        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr);
            return Err(format!("Compilation failed: {}", stderr));
        }

        // Promote compiled artifact into the shared cache path.
        // If another process already populated the cache, keep the cached file.
        if lib_path.exists() {
            let _ = fs::remove_file(&tmp_lib_path);
        } else if let Err(e) = fs::rename(&tmp_lib_path, &lib_path) {
            if lib_path.exists() {
                let _ = fs::remove_file(&tmp_lib_path);
            } else {
                return Err(format!("Failed to move compiled library into cache: {}", e));
            }
        }

        // Load compiled library
        unsafe {
            let lib = libloading::Library::new(&lib_path).map_err(|e| e.to_string())?;
            self.bind_compiled_library(lib)?;
        }
        self.compiled = true;
        self.shed_compiled_ir_state();
        Ok(false)
        }
    }

    #[cfg(not(feature = "aot"))]
    fn bind_compiled_library(&mut self, lib: CompiledLibrary) -> Result<(), String> {
        unsafe {
            let eval_fn = {
                let symbol: libloading::Symbol<CompiledEvalFn> =
                    lib.get(b"evaluate").map_err(|e| e.to_string())?;
                *symbol
            };
            let tick_fn = {
                let symbol = lib.get::<CompiledTickFn>(b"tick");
                symbol.ok().map(|loaded| *loaded)
            };
            self.compiled_sample_fn = if tick_fn.is_none() && self.has_compiled_samples() {
                Some(*lib.get::<CompiledSampleFn>(b"sample_inputs").map_err(|e| e.to_string())?)
            } else {
                None
            };
            self.compiled_eval_fn = Some(eval_fn);
            self.compiled_tick_fn = tick_fn;
        }
        self.compiled_lib = Some(lib);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[cfg(not(feature = "aot"))]
    fn generated_inputs_read_only_the_declared_bits_of_each_slot() {
        let model = serde_json::json!({"circt_json_version":1, "modules":[{
            "name":"lanes",
            "ports":[
                {"name":"a", "direction":"in", "width":9},
                {"name":"b", "direction":"in", "width":73},
                {"name":"y", "direction":"out", "width":9},
                {"name":"z", "direction":"out", "width":73}
            ],
            "assigns":[
                {"target":"y", "expr":{"kind":"signal", "name":"a", "width":9}},
                {"target":"z", "expr":{"kind":"signal", "name":"b", "width":73}}
            ]
        }]});
        let mut core = CoreSimulator::new(&model.to_string()).unwrap();
        let code = core.generate_core_code(true);
        core.compile_code(&code).unwrap();
        // Fill the unused bits too. A full slot read leaks them to the
        // output or performs needless high-word arithmetic downstream.
        core.signals[0] = u128::MAX;
        core.signals[1] = u128::MAX;
        core.evaluate();
        assert_eq!(core.signals[2], 511);
        assert_eq!(core.signals[3], (1u128 << 73) - 1);
    }

    #[test]
    #[cfg(not(feature = "aot"))]
    fn compiler_analysis_visits_shared_operands_once_per_root() {
        // Forty shared doublings take 41 records. Expanding their paths
        // during eligibility or dependency checks would exceed a trillion.
        let mut exprs = vec![serde_json::json!({"kind":"signal", "name":"a", "width":64})];
        for id in 0..40 {
            let child = serde_json::json!({"kind":"expr_ref", "id":id, "width":64});
            exprs.push(serde_json::json!({
                "kind":"binary", "op":"+", "left":child, "right":child, "width":64
            }));
        }
        let model = serde_json::json!({"circt_json_version":1, "modules":[{
            "name":"shared", "ports":[
                {"name":"a", "direction":"in", "width":64},
                {"name":"y", "direction":"out", "width":64}
            ],
            "exprs":exprs, "assigns":[
                {"target":"y", "expr":{"kind":"expr_ref", "id":40, "width":64}}
            ]
        }]});
        let core = CoreSimulator::new(&model.to_string()).unwrap();
        let root = &core.ir.assigns[0].expr;
        assert_eq!(core.expr_dependencies(root), HashSet::from([0]));
        assert!(!core.expr_requires_runtime_eval(root, &HashSet::new()));
        assert!(core.expr_requires_runtime_eval(root, &HashSet::from([0])));
        assert!(core.generate_core_code(false).len() < 200_000);
    }

    #[test]
    #[cfg(not(feature = "aot"))]
    fn generated_tick_settles_a_reset_chain_even_when_the_clock_is_low() {
        let fixture = serde_json::json!({
            "circt_json_version": 1, "modules": [{
                "name": "chain",
                "ports": [
                    {"name": "clk", "direction": "in", "width": 1},
                    {"name": "rst", "direction": "in", "width": 1},
                    {"name": "y", "direction": "out", "width": 8}
                ],
                "regs": [
                    {"name": "state", "width": 8, "reset_value": 11},
                    {"name": "active", "width": 1, "reset_value": 0}
                ],
                "assigns": [{"target": "y", "expr": {"kind": "signal", "name": "state", "width": 8}}],
                "processes": [
                    {"name": "data", "clocked": true, "clock": "clk",
                     "async_reset": {"signal": "active", "values": {"state": 42}},
                     "statements": [{"kind": "seq_assign", "target": "state",
                         "expr": {"kind": "signal", "name": "state", "width": 8}}]},
                    {"name": "enable", "clocked": true, "clock": "clk",
                     "async_reset": {"signal": "rst", "values": {"active": 1}},
                     "statements": [{"kind": "seq_assign", "target": "active",
                         "expr": {"kind": "literal", "value": 0, "width": 1}}]}
                ]
            }]
        });
        let mut core = CoreSimulator::new(&fixture.to_string()).unwrap();
        let code = core.generate_core_code(true);
        core.compile_code(&code).unwrap();
        assert!(core.compiled_tick().is_some());
        core.evaluate();
        assert_eq!(core.peek("y").unwrap(), 11);
        core.poke("rst", 1).unwrap();
        core.tick();
        assert_eq!(core.peek("y").unwrap(), 42);
        core.poke("rst", 0).unwrap();
        core.evaluate();
        assert_eq!(core.peek("y").unwrap(), 42);
    }

    #[test]
    #[cfg(not(feature = "aot"))]
    fn scheduled_sample_chunks_preserve_slot_numbers_and_pre_edge_values() {
        let mut fixture = serde_json::json!({
            "circt_json_version": 1, "modules": [{
                "name": "slices",
                "ports": [
                    {"name": "clk", "direction": "in", "width": 1},
                    {"name": "word", "direction": "in", "width": 257},
                    {"name": "previous", "direction": "out", "width": 8},
                    {"name": "current", "direction": "out", "width": 257}
                ],
                "regs": [{"name": "wide", "width": 257}, {"name": "saved", "width": 8}],
                "exprs": [{"kind": "signal", "name": "saved", "width": 8}],
                "assigns": [
                    {"target": "previous", "expr": {"kind": "signal", "name": "saved", "width": 8}},
                    {"target": "current", "expr": {"kind": "signal", "name": "wide", "width": 257}}
                ],
                "processes": [{"name": "sample", "clocked": true, "clock": "clk", "statements": [
                    {"kind": "seq_assign", "target": "wide",
                     "expr": {"kind": "signal", "name": "word", "width": 257}},
                    {"kind": "seq_assign", "target": "saved",
                     "expr": {"kind": "slice", "range_begin": 200, "range_end": 208, "width": 8,
                              "base": {"kind": "signal", "name": "wide", "width": 257}}}
                ]}]
            }]
        });
        // Slot zero runs on the host. The last copy is in a different
        // compiled helper from saved and must still read its old value.
        let module = &mut fixture["modules"][0];
        for i in 0..SCHEDULED_SAMPLES_PER_FN {
            let name = format!("copy_{i}");
            module["regs"].as_array_mut().unwrap().push(serde_json::json!({
                "name": name, "width": 8
            }));
            module["processes"][0]["statements"].as_array_mut().unwrap().push(serde_json::json!({
                "kind": "seq_assign", "target": name,
                "expr": {"kind": "expr_ref", "id": 0, "width": 8}
            }));
        }
        let last_copy = format!("copy_{}", SCHEDULED_SAMPLES_PER_FN - 1);
        let mut core = CoreSimulator::new(&fixture.to_string()).unwrap();
        assert!(!core.compiled_samples[0]);
        assert!(core.compiled_samples[1..].iter().all(|&compiled| compiled));
        let code = core.generate_core_code(false);
        assert!(code.contains("sample_chunk_1("));
        core.compile_code(&code).unwrap();
        assert!(core.compiled_sample_fn.is_some());
        assert!(core.compiled_tick().is_none());
        for (data, previous, older) in [(42, 0, 0), (17, 42, 0), (81, 17, 42)] {
            core.poke_word_by_name("word", 3, data << 8).unwrap();
            core.poke("clk", 0).unwrap();
            core.tick();
            core.poke("clk", 1).unwrap();
            core.tick();
            assert_eq!(core.peek("previous").unwrap(), previous);
            assert_eq!(core.peek("copy_0").unwrap(), older);
            assert_eq!(core.peek(&last_copy).unwrap(), older);
            assert_eq!(core.peek_word_by_name("current", 3).unwrap(), data << 8);
        }
    }

    #[test]
    #[cfg(not(feature = "aot"))]
    fn scheduled_sampler_reuses_shared_inputs_only_on_active_edges() {
        let json = serde_json::json!({
            "circt_json_version": 1, "modules": [{
                "name": "two_clocks",
                "ports": [
                    {"name": "a", "direction": "in", "width": 1},
                    {"name": "b", "direction": "in", "width": 1},
                    {"name": "data", "direction": "in", "width": 257}
                ],
                "regs": [{"name": "x", "width": 257}, {"name": "y", "width": 257}],
                "exprs": [{"kind": "signal", "name": "data", "width": 257}],
                "processes": [
                    {"name": "first", "clocked": true, "clock": "a", "statements": [
                        {"kind": "seq_assign", "target": "x", "expr": {"kind": "expr_ref", "id": 0, "width": 257}}
                    ]},
                    {"name": "second", "clocked": true, "clock": "b", "statements": [
                        {"kind": "seq_assign", "target": "y", "expr": {"kind": "expr_ref", "id": 0, "width": 257}}
                    ]}
                ]
            }]
        });
        let mut core = CoreSimulator::new(&json.to_string()).unwrap();
        core.shed_compiled_ir_state();
        core.poke("data", 42).unwrap();
        core.tick_rising_clocks[0] = true;
        core.sample_next_regs();
        assert_eq!(core.next_regs, [42, 0]);
        assert_eq!(core.runtime_expr_cache.borrow().get(0).unwrap().low_u128(), 42);
        core.poke("data", 17).unwrap();
        core.tick_rising_clocks[1] = true;
        core.sample_next_regs();
        assert_eq!(core.next_regs, [17, 17]);
    }

    #[test]
    fn uses_default_rustc_profile_for_small_generated_units() {
        let code = "fn evaluate() {}\n";
        let profile = CoreSimulator::rustc_profile_for_generated_code(code);
        assert_eq!(
            profile,
            (
                RUNTIME_RUSTC_OPT_LEVEL,
                RUNTIME_RUSTC_CODEGEN_UNITS,
                RUNTIME_RUSTC_TARGET_CPU,
            )
        );
    }

    #[test]
    fn uses_large_design_rustc_profile_for_huge_generated_units() {
        let code = "x".repeat(LARGE_RUSTC_SOURCE_BYTES_THRESHOLD + 1);
        let profile = CoreSimulator::rustc_profile_for_generated_code(&code);
        assert_eq!(
            profile,
            (
                LARGE_RUNTIME_RUSTC_OPT_LEVEL,
                LARGE_RUNTIME_RUSTC_CODEGEN_UNITS,
                RUNTIME_RUSTC_TARGET_CPU,
            )
        );
    }

    #[test]
    fn allows_runtime_fallback_assigns_without_tick_helpers() {
        let json = serde_json::json!({
            "circt_json_version": 1,
            "modules": [{
                "name": "top",
                "ports": [
                    { "name": "a", "direction": "in", "width": 64 },
                    { "name": "b", "direction": "in", "width": 64 },
                    { "name": "wide_out", "direction": "out", "width": 145 }
                ],
                "nets": [],
                "regs": [],
                "assigns": [
                    {
                        "target": "wide_out",
                        "expr": {
                            "kind": "concat",
                            "parts": [
                                { "kind": "literal", "value": 1, "width": 17 },
                                { "kind": "signal", "name": "a", "width": 64 },
                                { "kind": "signal", "name": "b", "width": 64 }
                            ],
                            "width": 145
                        }
                    }
                ],
                "processes": [],
                "memories": [],
                "write_ports": [],
                "sync_read_ports": []
            }]
        })
        .to_string();

        let sim = CoreSimulator::new(&json).expect("parse overwide compile blocker payload");
        assert!(sim.compile_fast_path_blocker(false).is_none());
    }

    #[test]
    fn reports_fast_path_blockers_for_runtime_fallback_assigns_when_tick_helpers_are_needed() {
        let json = serde_json::json!({
            "circt_json_version": 1,
            "modules": [{
                "name": "top",
                "ports": [
                    { "name": "a", "direction": "in", "width": 8 },
                    { "name": "b", "direction": "in", "width": 8 },
                    { "name": "sum", "direction": "out", "width": 8 }
                ],
                "nets": [],
                "regs": [],
                "assigns": [
                    {
                        "target": "sum",
                        "expr": {
                            "kind": "binary",
                            "op": "+",
                            "left": { "kind": "signal", "name": "a", "width": 8 },
                            "right": { "kind": "signal", "name": "b", "width": 8 },
                            "width": 8
                        }
                    }
                ],
                "processes": [],
                "memories": [],
                "write_ports": [],
                "sync_read_ports": []
            }]
        })
        .to_string();

        let mut sim = CoreSimulator::new(&json).expect("parse compile blocker payload");
        let target_idx = sim.name_to_idx.get("sum").copied().expect("sum signal");
        sim.runtime_comb_assigns = vec![(target_idx, 0)];
        let blocker = sim
            .compile_fast_path_blocker(true)
            .expect("runtime fallback should be rejected when tick helpers are needed");

        assert!(blocker.contains("runtime fallback"));
        assert!(blocker.contains("sum"));
    }
}
