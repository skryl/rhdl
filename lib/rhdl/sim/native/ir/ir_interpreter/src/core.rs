//! Core interpreter simulator for IR simulation
//!
//! This is the generic simulation infrastructure without example-specific code.
//! Extension modules add specialized functionality for specific use cases.

use crate::runtime_frontend::load_module;
pub use crate::runtime_frontend::model::*;
use std::cell::RefCell;
use std::collections::HashMap;

use crate::signal_value::{
    compute_mask as wide_mask,
    SignalValue,
};
use crate::runtime_value::RuntimeValue;

// ============================================================================
// Flat Operation Model - Direct Indexing, No Dispatch
// ============================================================================

/// Operand source - either a signal index or an immediate value
#[derive(Debug, Clone, Copy)]
pub enum Operand {
    Signal(usize),
    Immediate(u64),
    Temp(usize),
}

// Pool entries cache the producer's full result. Width adjustments belong
// to the individual use and cannot overwrite the value for a wider fanout.
#[derive(Default)]
struct FlatLocals {
    count: usize,
    values: HashMap<usize, Operand>,
}

impl FlatLocals {
    fn invalidate(&mut self) {
        self.count = 0;
        self.values.clear();
    }
}

/// Flattened operation with all arguments pre-resolved
#[derive(Clone, Copy)]
pub struct FlatOp {
    pub op_type: u8,
    pub dst: usize,
    pub arg0: u64,
    pub arg1: u64,
    pub arg2: u64,
}

// Operation type constants
pub const OP_COPY_SIG: u8 = 0;
pub const OP_COPY_IMM: u8 = 1;
pub const OP_COPY_TMP: u8 = 2;
pub const OP_NOT: u8 = 3;
pub const OP_REDUCE_AND: u8 = 4;
pub const OP_REDUCE_OR: u8 = 5;
pub const OP_REDUCE_XOR: u8 = 6;
pub const OP_AND: u8 = 7;
pub const OP_OR: u8 = 8;
pub const OP_XOR: u8 = 9;
pub const OP_ADD: u8 = 10;
pub const OP_SUB: u8 = 11;
pub const OP_MUL: u8 = 12;
pub const OP_DIV: u8 = 13;
pub const OP_MOD: u8 = 14;
pub const OP_SHL: u8 = 15;
pub const OP_SHR: u8 = 16;
pub const OP_EQ: u8 = 17;
pub const OP_NE: u8 = 18;
pub const OP_LT: u8 = 19;
pub const OP_GT: u8 = 20;
pub const OP_LE: u8 = 21;
pub const OP_GE: u8 = 22;
pub const OP_MUX: u8 = 23;
pub const OP_SLICE: u8 = 24;
pub const OP_CONCAT_INIT: u8 = 25;
pub const OP_CONCAT_ACCUM: u8 = 26;
pub const OP_CONCAT_FINISH: u8 = 27;
pub const OP_RESIZE: u8 = 28;
pub const OP_COPY_TO_SIG: u8 = 29;
pub const OP_MEM_READ: u8 = 30;
pub const OP_AND_SS: u8 = 32;
pub const OP_OR_SS: u8 = 33;
pub const OP_XOR_SS: u8 = 34;
pub const OP_EQ_SS: u8 = 35;
pub const OP_MUX_SSS: u8 = 36;
pub const OP_COPY_SIG_TO_SIG: u8 = 37;
pub const OP_AND_SI: u8 = 38;
pub const OP_OR_SI: u8 = 39;
pub const OP_SLICE_S: u8 = 40;
pub const OP_NOT_S: u8 = 41;
pub const OP_STORE_NEXT_REG: u8 = 42;
pub const OP_LITERAL: u8 = 43;

// Operand type tags
const TAG_SIGNAL: u64 = 0;
const TAG_IMMEDIATE: u64 = 1 << 62;
const TAG_TEMP: u64 = 2 << 62;
const TAG_MASK: u64 = 3 << 62;
const VAL_MASK: u64 = !(3u64 << 62);

impl FlatOp {
    #[inline(always)]
    pub fn encode_operand(op: Operand) -> u64 {
        match op {
            Operand::Signal(idx) => TAG_SIGNAL | (idx as u64),
            Operand::Immediate(val) => TAG_IMMEDIATE | (val & VAL_MASK),
            Operand::Temp(idx) => TAG_TEMP | (idx as u64),
        }
    }

    #[inline(always)]
    pub fn get_operand(signals: &[SignalValue], temps: &[SignalValue], encoded: u64) -> SignalValue {
        let tag = encoded & TAG_MASK;
        let val = encoded & VAL_MASK;
        if tag == TAG_SIGNAL {
            unsafe { *signals.get_unchecked(val as usize) }
        } else if tag == TAG_IMMEDIATE {
            val as SignalValue
        } else {
            unsafe { *temps.get_unchecked(val as usize) }
        }
    }
}

#[derive(Debug, Clone)]
struct ResolvedWritePort {
    memory_idx: usize,
    memory_depth: usize,
    memory_width: usize,
    clock_idx: usize,
    addr: ExprDef,
    data: ExprDef,
    enable: ExprDef,
}

// ============================================================================
// Core Interpreter Simulator
// ============================================================================

pub struct CoreSimulator {
    /// Signal values
    pub signals: Vec<SignalValue>,
    /// Temp values for intermediate computations
    pub temps: Vec<SignalValue>,
    /// Signal widths
    pub widths: Vec<usize>,
    /// Signal name to index mapping
    pub name_to_idx: HashMap<String, usize>,
    /// Input names
    pub input_names: Vec<String>,
    /// Output names
    pub output_names: Vec<String>,
    /// All combinational ops
    pub all_comb_ops: Vec<FlatOp>,
    /// All sequential ops
    pub all_seq_ops: Vec<FlatOp>,
    /// Runtime combinational assignments used for wide modules
    runtime_comb_assigns: Vec<(usize, ExprDef)>,
    /// Runtime sequential expressions used for wide modules
    seq_exprs: Vec<ExprDef>,
    /// Shared expression pool for compact sequential expressions
    exprs: Vec<ExprDef>,
    /// Direct incoming reference count for each compact expr id
    expr_ref_use_counts: Vec<usize>,
    /// Per-pass memoization for compact expr evaluation on the runtime path
    runtime_expr_cache: RefCell<RuntimeExprEvalCache>,
    /// Whether the fast 64-bit flat-op path is valid for this module
    use_flat_ops: bool,
    /// Total signal count
    signal_count: usize,
    /// Register count
    reg_count: usize,
    /// Next register values buffer
    pub next_regs: Vec<SignalValue>,
    /// High words for next register values wider than 128 bits
    wide_next_reg_words: Vec<Vec<u64>>,
    /// Sequential assignment targets
    pub seq_targets: Vec<usize>,
    /// Clock signal index for each sequential assignment
    pub seq_clocks: Vec<usize>,
    /// All unique clock signal indices
    pub clock_indices: Vec<usize>,
    direct_clock: Vec<usize>,
    async_resets: Vec<AsyncReset>,
    /// Previous clock values for edge detection
    pub prev_clock_values: Vec<SignalValue>,
    tick_rising_clocks: Vec<bool>,
    /// Pre-grouped clock domain assignments
    pub clock_domain_assigns: Vec<Vec<(usize, usize)>>,
    /// Reset values for registers
    pub reset_values: Vec<(usize, RuntimeValue)>,
    /// High words for signal values wider than 128 bits
    wide_signal_words: Vec<Vec<u64>>,
    /// Memory arrays
    pub memory_arrays: Vec<Vec<SignalValue>>,
    initial_memory: Vec<MemoryDef>,
    memory_widths: Vec<usize>,
    /// High words for memory entries wider than 128 bits
    wide_memory_words: Vec<Vec<Vec<u64>>>,
    /// Memory name to index mapping
    pub memory_name_to_idx: HashMap<String, usize>,
    /// Memory write ports
    write_ports: Vec<ResolvedWritePort>,
}

include!("../../common/runtime_clock.rs");
include!("../../common/runtime_eval.rs");

impl CoreSimulator {
    pub fn new(json: &str) -> Result<Self, String> {
        Self::from_bytes(json.as_bytes())
    }

    pub fn from_bytes(payload: &[u8]) -> Result<Self, String> {
        let ir: ModuleIR = load_module(payload)?;
        let expr_ref_use_counts = ir.expr_ref_use_counts();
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

        // Wires
        for net in &ir.nets {
            let idx = signals.len();
            signals.push(0u128);
            widths.push(net.width);
            name_to_idx.insert(net.name.clone(), idx);
        }

        // Registers
        let reg_count = ir.regs.len();
        let mut reset_values: Vec<(usize, RuntimeValue)> = Vec::new();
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

        let signal_count = signals.len();

        // Build memory arrays
        let mut memory_arrays = Vec::new();
        let mut wide_memory_words = Vec::new();
        let mut mem_name_to_idx = HashMap::new();
        for (idx, mem) in ir.memories.iter().enumerate() {
            let mut low = vec![0; mem.depth];
            let mut high = Vec::new();
            mem.restore_image(&mut low, &mut high);
            memory_arrays.push(low);
            wide_memory_words.push(high);
            mem_name_to_idx.insert(mem.name.clone(), idx);
        }
        let mem_depths: Vec<usize> = ir.memories.iter().map(|m| m.depth).collect();
        let mem_widths: Vec<usize> = ir.memories.iter().map(|m| m.width).collect();

        let schedule = ir.word_schedule(&name_to_idx, &widths, &mem_name_to_idx, 1_000_000);
        let use_flat_ops = schedule.is_some();
        let mut locals = FlatLocals::default();
        let mut runtime_comb_assigns = Vec::new();
        // Compile combinational assignments in topological order
        let mut max_temps = 0usize;
        let mut all_comb_ops: Vec<FlatOp> = Vec::new();
        for (index, assign) in ir.assigns.iter().enumerate() {
            let Some(&target) = name_to_idx.get(&assign.target) else { continue; };
            if let Some(invalidate) = &schedule {
                max_temps = max_temps.max(Self::compile_to_flat_ops(
                    &assign.expr, target, None, &name_to_idx, &mem_name_to_idx,
                    &widths, &ir.exprs, &mut all_comb_ops, &mut locals,
                ));
                if invalidate[index] {
                    locals.invalidate();
                }
            } else {
                runtime_comb_assigns.push((target, assign.expr.clone()));
            }
        }

        // All sequential RHS values observe one snapshot until commit.
        locals.invalidate();
        let mut all_seq_ops = Vec::new();
        let mut seq_targets = Vec::new();
        let mut seq_clocks = Vec::new();
        let mut seq_exprs = Vec::new();
        let mut clock_set = std::collections::HashSet::new();

        for process in &ir.processes {
            if !process.clocked {
                continue;
            }
            let clock_idx = process.clock.as_ref()
                .and_then(|c| name_to_idx.get(c).copied())
                .unwrap_or_else(|| *name_to_idx.get("clk_14m").unwrap_or(&0));
            clock_set.insert(clock_idx);

            for stmt in &process.statements {
                // Skip sequential statements with unknown targets (same as compiler behavior)
                if let Some(&target_idx) = name_to_idx.get(&stmt.target) {
                    if use_flat_ops {
                        max_temps = max_temps.max(Self::compile_to_flat_ops(
                            &stmt.expr, target_idx, Some(seq_targets.len()), &name_to_idx,
                            &mem_name_to_idx, &widths, &ir.exprs, &mut all_seq_ops, &mut locals,
                        ));
                    }
                    seq_targets.push(target_idx);
                    seq_clocks.push(clock_idx);
                    seq_exprs.push(stmt.expr.clone());
                }
            }
        }

        // Memory-only clocks also need edge history.
        for port in &ir.write_ports {
            let index = name_to_idx.get(&port.clock)
                .ok_or_else(|| format!("Unknown memory clock {}", port.clock))?;
            clock_set.insert(*index);
        }
        let mut clock_indices: Vec<usize> = clock_set.into_iter().collect();
        clock_indices.sort();
        let direct_clock = ir.direct_clock_tree("clk", &name_to_idx, &clock_indices);
        let async_resets = ir.async_resets(&name_to_idx, &widths)?;
        let prev_clock_values = vec![0u128; clock_indices.len()];

        let mut clock_domain_assigns: Vec<Vec<(usize, usize)>> = vec![Vec::new(); clock_indices.len()];
        for (seq_idx, &clk_idx) in seq_clocks.iter().enumerate() {
            if let Some(clock_list_idx) = clock_indices.iter().position(|&c| c == clk_idx) {
                clock_domain_assigns[clock_list_idx].push((seq_idx, seq_targets[seq_idx]));
            }
        }

        let mut write_ports: Vec<ResolvedWritePort> = Vec::new();
        for wp in &ir.write_ports {
            let Some(&memory_idx) = mem_name_to_idx.get(&wp.memory) else {
                continue;
            };
            let Some(&clock_idx) = name_to_idx.get(&wp.clock) else {
                continue;
            };
            write_ports.push(ResolvedWritePort {
                memory_idx,
                memory_depth: *mem_depths.get(memory_idx).unwrap_or(&0),
                memory_width: *mem_widths.get(memory_idx).unwrap_or(&64),
                clock_idx,
                addr: wp.addr.clone(),
                data: wp.data.clone(),
                enable: wp.enable.clone(),
            });
        }

        let temps = vec![0u128; max_temps + 1];
        let next_regs = vec![0u128; seq_targets.len()];
        let wide_next_reg_words = seq_targets
            .iter()
            .map(|&target_idx| {
                let width = widths.get(target_idx).copied().unwrap_or(0);
                if width > 128 {
                    vec![0u64; width.div_ceil(64).saturating_sub(2)]
                } else {
                    Vec::new()
                }
            })
            .collect();
        let mut wide_signal_words: Vec<Vec<u64>> = widths.iter()
            .map(|&width| vec![0; width.div_ceil(64).saturating_sub(2)])
            .collect();
        for (idx, value) in &reset_values {
            if widths[*idx] > 128 {
                wide_signal_words[*idx] = value.high_words(widths[*idx]);
            }
        }
        Ok(Self {
            signals,
            temps,
            widths,
            name_to_idx,
            input_names,
            output_names,
            all_comb_ops,
            all_seq_ops,
            runtime_comb_assigns,
            seq_exprs,
            exprs: ir.exprs.clone(),
            expr_ref_use_counts,
            runtime_expr_cache: RefCell::new(RuntimeExprEvalCache::new(expr_count)),
            use_flat_ops,
            signal_count,
            reg_count,
            next_regs,
            wide_next_reg_words,
            seq_targets,
            seq_clocks,
            clock_indices,
            direct_clock,
            async_resets,
            tick_rising_clocks: vec![false; prev_clock_values.len()],
            prev_clock_values,
            clock_domain_assigns,
            reset_values,
            wide_signal_words,
            memory_arrays,
            initial_memory: ir.memories,
            memory_widths: mem_widths,
            wide_memory_words,
            memory_name_to_idx: mem_name_to_idx,
            write_ports,
        })
    }

    #[inline(always)]
    pub fn compute_mask(width: usize) -> SignalValue {
        wide_mask(width)
    }

    fn signal_runtime_value(&self, idx: usize, width: usize) -> RuntimeValue {
        let low = self.signals.get(idx).copied().unwrap_or(0);
        let high_words = self.wide_signal_words.get(idx).map(Vec::as_slice).unwrap_or(&[]);
        RuntimeValue::from_split_words(low, high_words, width).mask(width)
    }

    fn store_signal_runtime_value(&mut self, idx: usize, width: usize, value: RuntimeValue) {
        let masked = value.mask(width);
        self.signals[idx] = masked.low_u128() & Self::compute_mask(width.min(128));
        if width > 128 {
            self.wide_signal_words[idx] = masked.high_words(width);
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
        let low = self.next_regs.get(idx).copied().unwrap_or(0);
        let high_words = self.wide_next_reg_words.get(idx).map(Vec::as_slice).unwrap_or(&[]);
        RuntimeValue::from_split_words(low, high_words, width).mask(width)
    }

    fn memory_runtime_value(&self, memory_idx: usize, width: usize, addr: usize) -> RuntimeValue {
        let low = self
            .memory_arrays
            .get(memory_idx)
            .and_then(|mem| mem.get(addr))
            .copied()
            .unwrap_or(0);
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

        {
            let Some(mem) = self.memory_arrays.get_mut(memory_idx) else {
                return;
            };
            if addr >= mem.len() {
                return;
            }
            mem[addr] = low;
        }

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

    fn expression_pool(&self) -> &[ExprDef] {
        &self.exprs
    }

    pub(crate) fn memory_layout(&self, index: usize) -> Option<(usize, usize)> {
        self.memory_arrays.get(index).map(|mem| (mem.len(), self.memory_widths[index]))
    }

    fn apply_write_ports_on_edge(&mut self) {
        if self.write_ports.is_empty() {
            return;
        }

        let mut writes: Vec<(usize, usize, usize, RuntimeValue)> = Vec::new();
        let cache = self.runtime_expr_cache.get_mut() as *mut RuntimeExprEvalCache;
        unsafe {
            (*cache).next_epoch();
            for wp in &self.write_ports {
                let slot = self.clock_indices.binary_search(&wp.clock_idx).expect("memory clock");
                if !self.tick_rising_clocks[slot] {
                    continue;
                }
                if (self.eval_expr_runtime_with_cache(&wp.enable, &mut *cache).low_u128() & 1) == 0 {
                    continue;
                }
                if wp.memory_depth == 0 {
                    continue;
                }

                let addr = (self.eval_expr_runtime_with_cache(&wp.addr, &mut *cache).low_u128() as usize) % wp.memory_depth;
                let data = self.eval_expr_runtime_with_cache(&wp.data, &mut *cache).mask(wp.memory_width);
                writes.push((wp.memory_idx, addr, wp.memory_width, data));
            }
        }

        for (memory_idx, addr, width, value) in writes {
            self.store_memory_runtime_value(memory_idx, width, addr, value);
        }
    }

    fn sample_next_regs_runtime(&mut self) {
        let cache = self.runtime_expr_cache.get_mut() as *mut RuntimeExprEvalCache;
        unsafe {
            (*cache).next_epoch();
            for idx in 0..self.seq_exprs.len() {
                let target_idx = self.seq_targets.get(idx).copied().unwrap_or(0);
                let target_width = self.widths.get(target_idx).copied().unwrap_or(0);
                let value = self.eval_expr_runtime_with_cache(&self.seq_exprs[idx], &mut *cache);
                self.store_next_reg_runtime_value(idx, target_width, value);
            }
        }
    }

    fn compile_to_flat_ops(
        expr: &ExprDef,
        target: usize,
        register: Option<usize>,
        names: &HashMap<String, usize>,
        memories: &HashMap<String, usize>,
        widths: &[usize],
        pool: &[ExprDef],
        ops: &mut Vec<FlatOp>,
        locals: &mut FlatLocals,
    ) -> usize {
        let result = Self::compile_expr_to_flat(
            expr, names, memories, widths, ops, &mut locals.count, pool, &mut locals.values,
        );
        let (op_type, dst, arg0) = match (register, result) {
            (Some(slot), value) => (OP_STORE_NEXT_REG, slot, FlatOp::encode_operand(value)),
            (None, Operand::Signal(index)) => (OP_COPY_SIG_TO_SIG, target, index as u64),
            (None, value) => (OP_COPY_TO_SIG, target, FlatOp::encode_operand(value)),
        };
        ops.push(FlatOp { op_type, dst, arg0, arg1: 0, arg2: Self::compute_mask(widths[target]) as u64 });
        locals.count
    }

    fn compile_expr_to_flat(
        expr: &ExprDef,
        name_to_idx: &HashMap<String, usize>,
        mem_name_to_idx: &HashMap<String, usize>,
        widths: &[usize],
        ops: &mut Vec<FlatOp>,
        temp_counter: &mut usize,
        pool: &[ExprDef],
        memo: &mut HashMap<usize, Operand>,
    ) -> Operand {
        match expr {
            ExprDef::Signal { name, .. } => {
                // Unknown signals evaluate to 0 (not index 0 which is reset)
                if let Some(&idx) = name_to_idx.get(name) {
                    Operand::Signal(idx)
                } else {
                    Operand::Immediate(0)
                }
            }
            ExprDef::SignalIndex { idx, .. } => Operand::Signal(*idx),
            ExprDef::Literal { parsed, .. } => {
                let value = parsed.as_ref().expect("prepared literal").low_u128() as u64;
                if value <= VAL_MASK {
                    return Operand::Immediate(value);
                }
                // The two tag bits in an encoded operand are not payload.
                let dst = *temp_counter;
                *temp_counter += 1;
                ops.push(FlatOp { op_type: OP_LITERAL, dst, arg0: value, arg1: 0, arg2: 0 });
                Operand::Temp(dst)
            }
            ExprDef::ExprRef { id, width } => {
                let mut result = if let Some(&value) = memo.get(id) {
                    value
                } else {
                    let value = Self::compile_expr_to_flat(
                        &pool[*id], name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo,
                    );
                    memo.insert(*id, value);
                    value
                };
                if *width < pool[*id].width() && *width < 64 {
                    let dst = *temp_counter;
                    *temp_counter += 1;
                    ops.push(FlatOp {
                        op_type: OP_RESIZE, dst, arg0: FlatOp::encode_operand(result),
                        arg1: 0, arg2: Self::compute_mask(*width) as u64,
                    });
                    result = Operand::Temp(dst);
                }
                result
            }
            ExprDef::UnaryOp { op, operand, width } => {
                let src = Self::compile_expr_to_flat(operand, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let mask = Self::compute_mask(*width) as u64;
                let dst = *temp_counter;
                *temp_counter += 1;

                let op_width = Self::expr_width(operand, widths, name_to_idx);
                let op_mask = Self::compute_mask(op_width) as u64;

                let op_type = match op.as_str() {
                    "~" | "not" => OP_NOT,
                    "&" | "reduce_and" => OP_REDUCE_AND,
                    "|" | "reduce_or" => OP_REDUCE_OR,
                    "^" | "reduce_xor" => OP_REDUCE_XOR,
                    _ => OP_COPY_TMP,
                };

                ops.push(FlatOp {
                    op_type,
                    dst,
                    arg0: FlatOp::encode_operand(src),
                    arg1: op_mask,
                    arg2: mask,
                });
                Operand::Temp(dst)
            }
            ExprDef::BinaryOp { op, left, right, width } => {
                let l = Self::compile_expr_to_flat(left, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let r = Self::compile_expr_to_flat(right, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let mask = Self::compute_mask(*width) as u64;
                let dst = *temp_counter;
                *temp_counter += 1;

                let emitted_specialized = match (&l, &r, op.as_str()) {
                    (Operand::Signal(l_idx), Operand::Signal(r_idx), "&") => {
                        ops.push(FlatOp { op_type: OP_AND_SS, dst, arg0: *l_idx as u64, arg1: *r_idx as u64, arg2: mask });
                        true
                    }
                    (Operand::Signal(l_idx), Operand::Signal(r_idx), "|") => {
                        ops.push(FlatOp { op_type: OP_OR_SS, dst, arg0: *l_idx as u64, arg1: *r_idx as u64, arg2: mask });
                        true
                    }
                    (Operand::Signal(l_idx), Operand::Signal(r_idx), "==") => {
                        ops.push(FlatOp { op_type: OP_EQ_SS, dst, arg0: *l_idx as u64, arg1: *r_idx as u64, arg2: mask });
                        true
                    }
                    _ => false,
                };

                if !emitted_specialized {
                    let op_type = match op.as_str() {
                        "&" => OP_AND,
                        "|" => OP_OR,
                        "^" => OP_XOR,
                        "+" => OP_ADD,
                        "-" => OP_SUB,
                        "*" => OP_MUL,
                        "/" => OP_DIV,
                        "%" => OP_MOD,
                        "<<" => OP_SHL,
                        ">>" => OP_SHR,
                        "==" => OP_EQ,
                        "!=" => OP_NE,
                        "<" => OP_LT,
                        ">" => OP_GT,
                        "<=" | "le" => OP_LE,
                        ">=" => OP_GE,
                        _ => OP_AND,
                    };

                    ops.push(FlatOp {
                        op_type,
                        dst,
                        arg0: FlatOp::encode_operand(l),
                        arg1: FlatOp::encode_operand(r),
                        arg2: mask,
                    });
                }
                Operand::Temp(dst)
            }
            ExprDef::Mux { condition, when_true, when_false, width } => {
                let cond = Self::compile_expr_to_flat(condition, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let t = Self::compile_expr_to_flat(when_true, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let f = Self::compile_expr_to_flat(when_false, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let dst = *temp_counter;
                *temp_counter += 1;

                ops.push(FlatOp {
                    op_type: OP_MUX,
                    dst,
                    arg0: FlatOp::encode_operand(cond),
                    arg1: FlatOp::encode_operand(t),
                    arg2: FlatOp::encode_operand(f),
                });

                let mask = Self::compute_mask(*width) as u64;
                let masked_dst = *temp_counter;
                *temp_counter += 1;
                ops.push(FlatOp {
                    op_type: OP_RESIZE,
                    dst: masked_dst,
                    arg0: FlatOp::encode_operand(Operand::Temp(dst)),
                    arg1: 0,
                    arg2: mask,
                });
                Operand::Temp(masked_dst)
            }
            ExprDef::Slice { base, low, width, .. } => {
                let src = Self::compile_expr_to_flat(base, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let mask = Self::compute_mask(*width) as u64;
                let dst = *temp_counter;
                *temp_counter += 1;

                ops.push(FlatOp {
                    op_type: OP_SLICE,
                    dst,
                    arg0: FlatOp::encode_operand(src),
                    arg1: *low as u64,
                    arg2: mask,
                });
                Operand::Temp(dst)
            }
            ExprDef::Concat { parts, width } => {
                let dst = *temp_counter;
                *temp_counter += 1;

                ops.push(FlatOp {
                    op_type: OP_CONCAT_INIT,
                    dst,
                    arg0: 0,
                    arg1: 0,
                    arg2: 0,
                });

                let mut shift_acc = 0u64;
                for part in parts.iter().rev() {
                    let src = Self::compile_expr_to_flat(part, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                    let part_width = Self::expr_width(part, widths, name_to_idx);
                    let part_mask = Self::compute_mask(part_width) as u64;

                    ops.push(FlatOp {
                        op_type: OP_CONCAT_ACCUM,
                        dst,
                        arg0: FlatOp::encode_operand(src),
                        arg1: shift_acc,
                        arg2: part_mask,
                    });
                    shift_acc += part_width as u64;
                }

                let final_mask = Self::compute_mask(*width) as u64;
                ops.push(FlatOp {
                    op_type: OP_CONCAT_FINISH,
                    dst,
                    arg0: 0,
                    arg1: 0,
                    arg2: final_mask,
                });
                Operand::Temp(dst)
            }
            ExprDef::Resize { expr, width } => {
                let src = Self::compile_expr_to_flat(expr, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                let mask = Self::compute_mask(*width) as u64;
                let dst = *temp_counter;
                *temp_counter += 1;

                ops.push(FlatOp {
                    op_type: OP_RESIZE,
                    dst,
                    arg0: FlatOp::encode_operand(src),
                    arg1: 0,
                    arg2: mask,
                });
                Operand::Temp(dst)
            }
            ExprDef::MemRead { memory, addr, width } => {
                // Unknown memories return 0
                if let Some(&mem_idx) = mem_name_to_idx.get(memory) {
                    let addr_op = Self::compile_expr_to_flat(addr, name_to_idx, mem_name_to_idx, widths, ops, temp_counter, pool, memo);
                    let mask = Self::compute_mask(*width) as u64;
                    let dst = *temp_counter;
                    *temp_counter += 1;

                    ops.push(FlatOp {
                        op_type: OP_MEM_READ,
                        dst,
                        arg0: mem_idx as u64,
                        arg1: FlatOp::encode_operand(addr_op),
                        arg2: mask,
                    });
                    Operand::Temp(dst)
                } else {
                    Operand::Immediate(0)
                }
            }
        }
    }

    fn expr_width(expr: &ExprDef, widths: &[usize], name_to_idx: &HashMap<String, usize>) -> usize {
        match expr {
            ExprDef::Signal { name, width } => {
                name_to_idx.get(name).and_then(|&idx| widths.get(idx).copied()).unwrap_or(*width)
            }
            ExprDef::SignalIndex { width, .. } | ExprDef::Literal { width, .. } => *width,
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

    pub fn poke(&mut self, name: &str, value: u64) -> Result<(), String> {
        self.poke_wide(name, value as SignalValue)
    }

    pub fn poke_wide(&mut self, name: &str, value: SignalValue) -> Result<(), String> {
        let idx = *self.name_to_idx.get(name)
            .ok_or_else(|| format!("Unknown signal: {}", name))?;
        let width = self.widths.get(idx).copied().unwrap_or(0);
        self.store_signal_runtime_value(idx, width, RuntimeValue::from_u128(value, width));
        Ok(())
    }

    pub fn poke_word_by_name(&mut self, name: &str, word_idx: usize, value: u64) -> Result<(), String> {
        let idx = *self.name_to_idx.get(name)
            .ok_or_else(|| format!("Unknown signal: {}", name))?;
        self.poke_word_by_idx(idx, word_idx, value);
        Ok(())
    }

    pub fn peek(&self, name: &str) -> Result<u64, String> {
        Ok(self.peek_wide(name)? as u64)
    }

    pub fn peek_wide(&self, name: &str) -> Result<SignalValue, String> {
        let idx = *self.name_to_idx.get(name)
            .ok_or_else(|| format!("Unknown signal: {}", name))?;
        let width = self.widths.get(idx).copied().unwrap_or(0);
        Ok(self.signal_runtime_value(idx, width).low_u128())
    }

    pub fn peek_word_by_name(&self, name: &str, word_idx: usize) -> Result<u64, String> {
        let idx = *self.name_to_idx.get(name)
            .ok_or_else(|| format!("Unknown signal: {}", name))?;
        Ok(self.peek_word_by_idx(idx, word_idx))
    }

    #[inline(always)]
    pub fn poke_by_idx(&mut self, idx: usize, value: u64) {
        self.poke_wide_by_idx(idx, value as SignalValue);
    }

    #[inline(always)]
    pub fn poke_wide_by_idx(&mut self, idx: usize, value: SignalValue) {
        if idx >= self.signals.len() {
            return;
        }
        let width = self.widths.get(idx).copied().unwrap_or(0);
        self.store_signal_runtime_value(idx, width, RuntimeValue::from_u128(value, width));
    }

    #[inline(always)]
    pub fn poke_word_by_idx(&mut self, idx: usize, word_idx: usize, value: u64) {
        if idx >= self.signals.len() {
            return;
        }
        let width = self.widths.get(idx).copied().unwrap_or(0);
        let current = self.signal_runtime_value(idx, width);
        let updated = current.with_word(width, word_idx, value);
        self.store_signal_runtime_value(idx, width, updated);
    }

    #[inline(always)]
    pub fn peek_word_by_idx(&self, idx: usize, word_idx: usize) -> u64 {
        if idx >= self.signals.len() {
            return 0;
        }
        let width = self.widths.get(idx).copied().unwrap_or(0);
        self.signal_runtime_value(idx, width).word(width, word_idx)
    }

    #[inline(always)]
    pub fn peek_by_idx(&self, idx: usize) -> u64 {
        self.peek_wide_by_idx(idx) as u64
    }

    #[inline(always)]
    pub fn peek_wide_by_idx(&self, idx: usize) -> SignalValue {
        if idx >= self.signals.len() {
            return 0;
        }
        let width = self.widths.get(idx).copied().unwrap_or(0);
        self.signal_runtime_value(idx, width).low_u128()
    }

    pub fn get_signal_idx(&self, name: &str) -> Option<usize> {
        self.name_to_idx.get(name).copied()
    }

    #[inline(always)]
    fn execute_flat_op(signals: &mut [SignalValue], temps: &mut [SignalValue], memories: &[Vec<SignalValue>], op: &FlatOp) {
        match op.op_type {
            OP_COPY_TO_SIG => {
                let val = FlatOp::get_operand(signals, temps, op.arg0) & (op.arg2 as SignalValue);
                unsafe { *signals.get_unchecked_mut(op.dst) = val; }
            }
            OP_LITERAL => temps[op.dst] = op.arg0 as SignalValue,
            OP_COPY_SIG | OP_COPY_IMM | OP_COPY_TMP => {
                let val = FlatOp::get_operand(signals, temps, op.arg0) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = val; }
            }
            OP_NOT => {
                let val = (!FlatOp::get_operand(signals, temps, op.arg0)) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = val; }
            }
            OP_REDUCE_AND => {
                let val = FlatOp::get_operand(signals, temps, op.arg0);
                let mask = op.arg1 as SignalValue;
                let result = ((val & mask) == mask) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_REDUCE_OR => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0) != 0) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_REDUCE_XOR => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0).count_ones() as SignalValue) & 1;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_AND => {
                let result = FlatOp::get_operand(signals, temps, op.arg0) & FlatOp::get_operand(signals, temps, op.arg1);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_OR => {
                let result = FlatOp::get_operand(signals, temps, op.arg0) | FlatOp::get_operand(signals, temps, op.arg1);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_XOR => {
                let result = FlatOp::get_operand(signals, temps, op.arg0) ^ FlatOp::get_operand(signals, temps, op.arg1);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_ADD => {
                let result = FlatOp::get_operand(signals, temps, op.arg0).wrapping_add(FlatOp::get_operand(signals, temps, op.arg1)) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_SUB => {
                let result = FlatOp::get_operand(signals, temps, op.arg0).wrapping_sub(FlatOp::get_operand(signals, temps, op.arg1)) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_MUL => {
                let result = FlatOp::get_operand(signals, temps, op.arg0).wrapping_mul(FlatOp::get_operand(signals, temps, op.arg1)) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_DIV => {
                let r = FlatOp::get_operand(signals, temps, op.arg1);
                let result = if r != 0 { FlatOp::get_operand(signals, temps, op.arg0) / r } else { 0 };
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_MOD => {
                let r = FlatOp::get_operand(signals, temps, op.arg1);
                let result = if r != 0 { FlatOp::get_operand(signals, temps, op.arg0) % r } else { 0 };
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_SHL => {
                let shift = FlatOp::get_operand(signals, temps, op.arg1).min(127) as u32;
                let result = (FlatOp::get_operand(signals, temps, op.arg0) << shift) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_SHR => {
                let shift = FlatOp::get_operand(signals, temps, op.arg1).min(127) as u32;
                let result = FlatOp::get_operand(signals, temps, op.arg0) >> shift;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_EQ => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0) == FlatOp::get_operand(signals, temps, op.arg1)) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_NE => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0) != FlatOp::get_operand(signals, temps, op.arg1)) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_LT => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0) < FlatOp::get_operand(signals, temps, op.arg1)) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_GT => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0) > FlatOp::get_operand(signals, temps, op.arg1)) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_LE => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0) <= FlatOp::get_operand(signals, temps, op.arg1)) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_GE => {
                let result = (FlatOp::get_operand(signals, temps, op.arg0) >= FlatOp::get_operand(signals, temps, op.arg1)) as SignalValue;
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_MUX => {
                let c = FlatOp::get_operand(signals, temps, op.arg0);
                let t = FlatOp::get_operand(signals, temps, op.arg1);
                let f = FlatOp::get_operand(signals, temps, op.arg2);
                let select = (c != 0) as SignalValue;
                let result = (select.wrapping_neg() & t) | ((!select.wrapping_neg()) & f);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_SLICE => {
                let shift = op.arg1 as u32;
                let result = (FlatOp::get_operand(signals, temps, op.arg0) >> shift) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_CONCAT_INIT => {
                unsafe { *temps.get_unchecked_mut(op.dst) = 0; }
            }
            OP_CONCAT_ACCUM => {
                let part = FlatOp::get_operand(signals, temps, op.arg0) & (op.arg2 as SignalValue);
                let shift = op.arg1 as usize;
                unsafe {
                    let current = *temps.get_unchecked(op.dst);
                    *temps.get_unchecked_mut(op.dst) = current | (part << shift);
                }
            }
            OP_CONCAT_FINISH => {
                unsafe {
                    let val = *temps.get_unchecked(op.dst);
                    *temps.get_unchecked_mut(op.dst) = val & (op.arg2 as SignalValue);
                }
            }
            OP_RESIZE => {
                let result = FlatOp::get_operand(signals, temps, op.arg0) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_MEM_READ => {
                let mem_idx = op.arg0 as usize;
                let addr = FlatOp::get_operand(signals, temps, op.arg1) as usize;
                let result = if mem_idx < memories.len() {
                    let mem = &memories[mem_idx];
                    if addr < mem.len() { mem[addr] } else { 0 }
                } else {
                    0
                };
                unsafe { *temps.get_unchecked_mut(op.dst) = result & (op.arg2 as SignalValue); }
            }
            // Specialized signal-signal operations (must be in execute_flat_op, not just evaluate)
            OP_AND_SS => {
                let result = unsafe { *signals.get_unchecked(op.arg0 as usize) & *signals.get_unchecked(op.arg1 as usize) };
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_OR_SS => {
                let result = unsafe { *signals.get_unchecked(op.arg0 as usize) | *signals.get_unchecked(op.arg1 as usize) };
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_XOR_SS => {
                let result = unsafe { *signals.get_unchecked(op.arg0 as usize) ^ *signals.get_unchecked(op.arg1 as usize) };
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_EQ_SS => {
                let result = unsafe { (*signals.get_unchecked(op.arg0 as usize) == *signals.get_unchecked(op.arg1 as usize)) as SignalValue };
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_MUX_SSS => {
                let c = unsafe { *signals.get_unchecked(op.arg0 as usize) };
                let t = unsafe { *signals.get_unchecked(op.arg1 as usize) };
                let f = unsafe { *signals.get_unchecked(op.arg2 as usize) };
                let select = (c != 0) as SignalValue;
                let result = (select.wrapping_neg() & t) | ((!select.wrapping_neg()) & f);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_COPY_SIG_TO_SIG => {
                let val = unsafe { *signals.get_unchecked(op.arg0 as usize) } & (op.arg2 as SignalValue);
                unsafe { *signals.get_unchecked_mut(op.dst) = val; }
            }
            OP_AND_SI => {
                let result = unsafe { *signals.get_unchecked(op.arg0 as usize) } & (op.arg1 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_OR_SI => {
                let result = unsafe { *signals.get_unchecked(op.arg0 as usize) } | (op.arg1 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_SLICE_S => {
                let result = (unsafe { *signals.get_unchecked(op.arg0 as usize) } >> op.arg1 as u32) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            OP_NOT_S => {
                let result = (!unsafe { *signals.get_unchecked(op.arg0 as usize) }) & (op.arg2 as SignalValue);
                unsafe { *temps.get_unchecked_mut(op.dst) = result; }
            }
            _ => {}
        }
    }

    #[inline(always)]
    fn evaluate_no_clock_capture(&mut self) {
        if !self.use_flat_ops {
            let cache = self.runtime_expr_cache.get_mut() as *mut RuntimeExprEvalCache;
            unsafe {
                (*cache).next_epoch();
                for idx in 0..self.runtime_comb_assigns.len() {
                    let (target_idx, expr) = &self.runtime_comb_assigns[idx];
                    let value = self.eval_expr_runtime_with_cache(expr, &mut *cache);
                    self.store_signal_runtime_value(*target_idx, self.widths[*target_idx], value);
                }
            }
            return;
        }

        let signals = &mut self.signals;
        let temps = &mut self.temps;
        let memories = &self.memory_arrays;

        for op in &self.all_comb_ops {
                match op.op_type {
                    OP_COPY_TO_SIG => {
                        let val = FlatOp::get_operand(signals, temps, op.arg0) & (op.arg2 as SignalValue);
                        unsafe { *signals.get_unchecked_mut(op.dst) = val; }
                    }
                OP_AND => {
                    let result = FlatOp::get_operand(signals, temps, op.arg0) & FlatOp::get_operand(signals, temps, op.arg1);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_OR => {
                    let result = FlatOp::get_operand(signals, temps, op.arg0) | FlatOp::get_operand(signals, temps, op.arg1);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_MUX => {
                    let c = FlatOp::get_operand(signals, temps, op.arg0);
                    let t = FlatOp::get_operand(signals, temps, op.arg1);
                    let f = FlatOp::get_operand(signals, temps, op.arg2);
                    let select = (c != 0) as SignalValue;
                    let result = (select.wrapping_neg() & t) | ((!select.wrapping_neg()) & f);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_RESIZE => {
                    let result = FlatOp::get_operand(signals, temps, op.arg0) & (op.arg2 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_EQ => {
                    let result = (FlatOp::get_operand(signals, temps, op.arg0) == FlatOp::get_operand(signals, temps, op.arg1)) as SignalValue;
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_NOT => {
                    let val = (!FlatOp::get_operand(signals, temps, op.arg0)) & (op.arg2 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = val; }
                }
                OP_XOR => {
                    let result = FlatOp::get_operand(signals, temps, op.arg0) ^ FlatOp::get_operand(signals, temps, op.arg1);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_SLICE => {
                    let shift = op.arg1 as u32;
                    let result = (FlatOp::get_operand(signals, temps, op.arg0) >> shift) & (op.arg2 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_SHL => {
                    let shift = FlatOp::get_operand(signals, temps, op.arg1).min(127) as u32;
                    let result = (FlatOp::get_operand(signals, temps, op.arg0) << shift) & (op.arg2 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_ADD => {
                    let result = FlatOp::get_operand(signals, temps, op.arg0).wrapping_add(FlatOp::get_operand(signals, temps, op.arg1)) & (op.arg2 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_AND_SS => {
                    let result = unsafe { *signals.get_unchecked(op.arg0 as usize) & *signals.get_unchecked(op.arg1 as usize) };
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_OR_SS => {
                    let result = unsafe { *signals.get_unchecked(op.arg0 as usize) | *signals.get_unchecked(op.arg1 as usize) };
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_XOR_SS => {
                    let result = unsafe { *signals.get_unchecked(op.arg0 as usize) ^ *signals.get_unchecked(op.arg1 as usize) };
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_EQ_SS => {
                    let result = unsafe { (*signals.get_unchecked(op.arg0 as usize) == *signals.get_unchecked(op.arg1 as usize)) as SignalValue };
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_MUX_SSS => {
                    let c = unsafe { *signals.get_unchecked(op.arg0 as usize) };
                    let t = unsafe { *signals.get_unchecked(op.arg1 as usize) };
                    let f = unsafe { *signals.get_unchecked(op.arg2 as usize) };
                    let select = (c != 0) as SignalValue;
                    let result = (select.wrapping_neg() & t) | ((!select.wrapping_neg()) & f);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                    OP_COPY_SIG_TO_SIG => {
                        let val = unsafe { *signals.get_unchecked(op.arg0 as usize) } & (op.arg2 as SignalValue);
                        unsafe { *signals.get_unchecked_mut(op.dst) = val; }
                    }
                OP_AND_SI => {
                    let result = unsafe { *signals.get_unchecked(op.arg0 as usize) } & (op.arg1 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_OR_SI => {
                    let result = unsafe { *signals.get_unchecked(op.arg0 as usize) } | (op.arg1 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_SLICE_S => {
                    let result = (unsafe { *signals.get_unchecked(op.arg0 as usize) } >> op.arg1 as u32) & (op.arg2 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                OP_NOT_S => {
                    let result = (!unsafe { *signals.get_unchecked(op.arg0 as usize) }) & (op.arg2 as SignalValue);
                    unsafe { *temps.get_unchecked_mut(op.dst) = result; }
                }
                    _ => Self::execute_flat_op(signals, temps, memories, op),
                }
        }

    }

    #[inline(always)]
    pub fn evaluate(&mut self) {
        self.settle_combinational();

        // Mirror compiler semantics so direct low-phase evaluate() calls record
        // the current clock levels for the next tick() edge check.
        for (i, &clk_idx) in self.clock_indices.iter().enumerate() {
            self.prev_clock_values[i] = self.signals[clk_idx];
        }
    }

    #[inline(always)]
    fn tick_mode(&mut self, settled: bool) {
        self.tick_scheduled(settled);
    }

    #[inline(always)]
    fn settle_combinational(&mut self) {
        self.evaluate_no_clock_capture();
        self.settle_async_resets();
    }

    fn sample_next_regs(&mut self) {
        if self.use_flat_ops {
            for op in &self.all_seq_ops {
                match op.op_type {
                    OP_STORE_NEXT_REG => {
                        let val = FlatOp::get_operand(&self.signals, &self.temps, op.arg0) & (op.arg2 as SignalValue);
                        unsafe { *self.next_regs.get_unchecked_mut(op.dst) = val; }
                    }
                    _ => {
                        Self::execute_flat_op(&mut self.signals, &mut self.temps, &self.memory_arrays, op);
                    }
                }
            }
        } else {
            self.sample_next_regs_runtime();
        }
    }

    fn commit_sample(&mut self, seq: usize, target: usize) {
        if self.use_flat_ops {
            self.signals[target] = self.next_regs[seq];
        } else {
            let width = self.widths[target];
            let value = self.next_reg_runtime_value(seq, width);
            self.store_signal_runtime_value(target, width, value);
        }
    }

    pub fn reset(&mut self) {
        for (idx, mem) in self.initial_memory.iter().enumerate() {
            self.memory_arrays[idx][mem.initial_data.len()..].fill(0);
            mem.restore_image(&mut self.memory_arrays[idx], &mut self.wide_memory_words[idx]);
        }
        for val in self.signals.iter_mut() {
            *val = 0;
        }
        for words in self.wide_signal_words.iter_mut() {
            words.fill(0);
        }
        for val in self.temps.iter_mut() {
            *val = 0;
        }
        for words in self.wide_next_reg_words.iter_mut() {
            words.fill(0);
        }
        for val in self.prev_clock_values.iter_mut() {
            *val = 0;
        }
        for idx in 0..self.reset_values.len() {
            let (signal_idx, reset_val) = self.reset_values[idx].clone();
            let width = self.widths.get(signal_idx).copied().unwrap_or(0);
            self.store_signal_runtime_value(signal_idx, width, reset_val);
        }
    }

    pub fn signal_count(&self) -> usize {
        self.signal_count
    }

    pub fn reg_count(&self) -> usize {
        self.reg_count
    }

}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn shared_pool_is_invalidated_by_a_write_to_a_previously_read_signal() {
        let payload = json!({
            "circt_json_version": 1,
            "modules": [{
                "name": "feedback",
                "ports": [{"name":"q","direction":"out","width":1},
                          {"name":"next","direction":"out","width":1}],
                "assigns": [
                    {"target":"q","expr":{"kind":"expr_ref","id":0,"width":1}},
                    {"target":"next","expr":{"kind":"expr_ref","id":0,"width":1}}
                ],
                "exprs": [{"kind":"binary","op":"^","width":1,
                    "left":{"kind":"signal","name":"q","width":1},
                    "right":{"kind":"literal","value":1,"width":1}}]
            }]
        });
        let mut sim = CoreSimulator::new(&payload.to_string()).unwrap();
        assert!(sim.use_flat_ops);
        for _ in 0..4 {
            sim.evaluate();
            assert_ne!(sim.peek("q").unwrap(), sim.peek("next").unwrap());
        }
    }

    #[test]
    fn pooled_logic_emits_once_before_a_fanout_to_distinct_outputs() {
        let payload = json!({
            "circt_json_version": 1,
            "modules": [{
                "name":"fanout",
                "ports":[{"name":"a","direction":"in","width":8},
                         {"name":"lo","direction":"out","width":4},
                         {"name":"y","direction":"out","width":8},
                         {"name":"z","direction":"out","width":8}],
                "assigns":[
                    {"target":"lo","expr":{"kind":"expr_ref","id":0,"width":4}},
                    {"target":"y","expr":{"kind":"expr_ref","id":0,"width":8}},
                    {"target":"z","expr":{"kind":"expr_ref","id":0,"width":8}}
                ],
                "exprs":[{"kind":"binary","op":"+","width":8,
                    "left":{"kind":"signal","name":"a","width":8},
                    "right":{"kind":"literal","value":1,"width":8}}]
            }]
        });
        let mut sim = CoreSimulator::new(&payload.to_string()).unwrap();
        assert!(sim.use_flat_ops);
        for a in [0, 17, 254, 255] {
            sim.poke("a", a).unwrap();
            sim.evaluate();
            assert_eq!(sim.peek("lo").unwrap(), (a + 1) & 15);
            assert_eq!(sim.peek("y").unwrap(), (a + 1) & 255);
            assert_eq!(sim.peek("z").unwrap(), (a + 1) & 255);
        }
        assert_eq!(sim.all_comb_ops.iter().filter(|op| op.op_type == OP_ADD).count(), 1);
    }

    #[test]
    fn literal_tie_offs_retain_all_probe_bits_on_the_word_path() {
        let mut module = json!({
            "name":"tie_off",
            "ports":[{"name":"clk","direction":"in","width":1},
                     {"name":"d","direction":"in","width":8},
                     {"name":"y","direction":"out","width":8}],
            "nets":[{"name":"tie","width":129}],
            "assigns":[
                {"target":"tie","expr":{"kind":"expr_ref","id":0,"width":129}},
                {"target":"y","expr":{"kind":"signal","name":"d","width":8}}
            ],
            "exprs":[{"kind":"literal","value":"340282366920938463481821351505477763075","width":129}]
        });
        let payload = |unit: &serde_json::Value| {
            json!({"circt_json_version":1,"modules":[unit]}).to_string()
        };
        let mut sim = CoreSimulator::new(&payload(&module)).unwrap();
        assert!(sim.use_flat_ops);
        for input in [0, 255, 17] {
            sim.poke("d", input).unwrap();
            sim.poke_word_by_name("tie", 2, 0).unwrap();
            sim.evaluate();
            assert_eq!(sim.peek("y").unwrap(), input);
            for (word, expected) in [3, 1, 1].into_iter().enumerate() {
                assert_eq!(sim.peek_word_by_name("tie", word).unwrap(), expected);
            }
        }

        // Reading the high bit requires a real multiword evaluation.
        module["assigns"][1]["expr"] = json!({
            "kind":"slice","width":1,"low":128,"high":128,
            "base":{"kind":"signal","name":"tie","width":129}
        });
        let mut sim = CoreSimulator::new(&payload(&module)).unwrap();
        assert!(!(sim.use_flat_ops));
        sim.evaluate();
        assert_eq!(sim.peek("y").unwrap(), 1);
    }

    fn counter_noncompact_payload() -> String {
        json!({
            "circt_json_version": 1,
            "modules": [{
                "name": "ir_input_format_counter",
                "ports": [
                    { "name": "clk", "direction": "in", "width": 1, "default": serde_json::Value::Null },
                    { "name": "rst", "direction": "in", "width": 1, "default": serde_json::Value::Null },
                    { "name": "en", "direction": "in", "width": 1, "default": serde_json::Value::Null },
                    { "name": "q", "direction": "out", "width": 4, "default": serde_json::Value::Null }
                ],
                "nets": [],
                "regs": [{ "name": "q", "width": 4, "reset_value": 0 }],
                "assigns": [],
                "processes": [{
                    "name": "seq_logic",
                    "clocked": true,
                    "clock": "clk",
                    "sensitivity_list": [],
                    "statements": [{
                        "kind": "if",
                        "condition": { "kind": "signal", "name": "rst", "width": 1 },
                        "then_statements": [{
                            "kind": "seq_assign",
                            "target": "q",
                            "expr": { "kind": "literal", "value": 0, "width": 4 }
                        }],
                        "else_statements": [{
                            "kind": "seq_assign",
                            "target": "q",
                            "expr": {
                                "kind": "mux",
                                "condition": { "kind": "signal", "name": "en", "width": 1 },
                                "when_true": {
                                    "kind": "binary",
                                    "op": "+",
                                    "left": { "kind": "signal", "name": "q", "width": 4 },
                                    "right": {
                                        "kind": "resize",
                                        "expr": { "kind": "literal", "value": 1, "width": 1 },
                                        "width": 4
                                    },
                                    "width": 5
                                },
                                "when_false": { "kind": "signal", "name": "q", "width": 4 },
                                "width": 5
                            }
                        }]
                    }]
                }],
                "instances": [],
                "memories": [],
                "write_ports": [],
                "sync_read_ports": [],
                "parameters": {}
            }]
        }).to_string()
    }

    fn counter_compact_payload() -> String {
        json!({
            "circt_json_version": 1,
            "modules": [{
                "name": "ir_input_format_counter",
                "ports": [
                    { "name": "clk", "direction": "in", "width": 1, "default": serde_json::Value::Null },
                    { "name": "rst", "direction": "in", "width": 1, "default": serde_json::Value::Null },
                    { "name": "en", "direction": "in", "width": 1, "default": serde_json::Value::Null },
                    { "name": "q", "direction": "out", "width": 4, "default": serde_json::Value::Null }
                ],
                "nets": [],
                "regs": [{ "name": "q", "width": 4, "reset_value": 0 }],
                "assigns": [],
                "processes": [{
                    "name": "seq_logic",
                    "clocked": true,
                    "clock": "clk",
                    "sensitivity_list": [],
                    "statements": [{
                        "kind": "if",
                        "condition": { "kind": "signal", "name": "rst", "width": 1 },
                        "then_statements": [{
                            "kind": "seq_assign",
                            "target": "q",
                            "expr": { "kind": "literal", "value": 0, "width": 4 }
                        }],
                        "else_statements": [{
                            "kind": "seq_assign",
                            "target": "q",
                            "expr": { "kind": "expr_ref", "id": 0, "width": 5 }
                        }]
                    }]
                }],
                "instances": [],
                "memories": [],
                "write_ports": [],
                "sync_read_ports": [],
                "parameters": {},
                "exprs": [
                    {
                        "kind": "mux",
                        "condition": { "kind": "signal", "name": "en", "width": 1 },
                        "when_true": { "kind": "expr_ref", "id": 1, "width": 5 },
                        "when_false": { "kind": "signal", "name": "q", "width": 4 },
                        "width": 5
                    },
                    {
                        "kind": "binary",
                        "op": "+",
                        "left": { "kind": "signal", "name": "q", "width": 4 },
                        "right": { "kind": "expr_ref", "id": 2, "width": 4 },
                        "width": 5
                    },
                    {
                        "kind": "resize",
                        "expr": { "kind": "literal", "value": 1, "width": 1 },
                        "width": 4
                    }
                ]
            }]
        }).to_string()
    }

    fn drive_counter(sim: &mut CoreSimulator) -> Vec<u64> {
        let sequence = [
            (true, false),
            (false, true),
            (false, true),
            (false, false),
            (false, true),
        ];

        let mut values = Vec::new();
        for (rst, en) in sequence {
            sim.poke("rst", if rst { 1 } else { 0 }).unwrap();
            sim.poke("en", if en { 1 } else { 0 }).unwrap();
            sim.poke("clk", 0).unwrap();
            sim.evaluate();
            sim.poke("clk", 1).unwrap();
            sim.tick();
            values.push(sim.peek("q").unwrap());
        }
        values
    }

    #[test]
    fn compact_counter_preserves_guarded_sequential_assignments() {
        let sim = CoreSimulator::new(&counter_compact_payload()).unwrap();
        assert!(sim.use_flat_ops);
        let q = sim.name_to_idx["q"];
        assert_eq!(sim.seq_targets, [q, q]);
        let [ExprDef::ExprRef { id: reset, .. }, ExprDef::ExprRef { id: update, .. }] =
            sim.seq_exprs.as_slice()
        else {
            panic!("expected pooled reset and update expressions: {:?}", sim.seq_exprs);
        };

        // Each guarded assignment retains its predecessor on the inactive path.
        let ExprDef::Mux { condition, when_true, when_false, width: 4 } = &sim.exprs[*reset] else {
            panic!("expected a four-bit reset mux");
        };
        assert!(matches!(condition.as_ref(), ExprDef::ExprRef { id, .. }
            if matches!(&sim.exprs[*id], ExprDef::Signal { name, width: 1 } if name == "rst")));
        assert!(matches!(when_true.as_ref(), ExprDef::Literal { value, width: 4, .. } if value == "0"));
        assert!(matches!(when_false.as_ref(), ExprDef::Signal { name, width: 4 } if name == "q"));

        let ExprDef::Mux { when_true, when_false, width: 5, .. } = &sim.exprs[*update] else {
            panic!("expected a five-bit update mux");
        };
        assert!(matches!(when_true.as_ref(), ExprDef::ExprRef { id, width: 5 }
            if matches!(&sim.exprs[*id], ExprDef::Mux { width: 5, .. })));
        assert!(matches!(when_false.as_ref(), ExprDef::ExprRef { id, .. } if id == reset));
    }

    #[test]
    fn compact_counter_payload_matches_noncompact_behavior() {
        let expected = vec![0, 1, 2, 2, 3];

        let noncompact_payload = counter_noncompact_payload();
        let mut noncompact = CoreSimulator::new(&noncompact_payload).unwrap();
        assert_eq!(drive_counter(&mut noncompact), expected);

        let compact_payload = counter_compact_payload();
        let mut compact = CoreSimulator::new(&compact_payload).unwrap();
        assert_eq!(drive_counter(&mut compact), expected);
    }
}
