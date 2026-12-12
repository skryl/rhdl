//! Core Cranelift JIT compiler for IR simulation
//!
//! This module contains the generic JIT compiler and simulator without
//! any example-specific code. Extensions for Apple II and MOS6502
//! are in separate modules.

use serde::Deserialize;
use crate::runtime_frontend::{parse_module, ExpressionStorage};
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};

use crate::signal_value::{
    deserialize_optional_signal_value,
    deserialize_signal_values,
    deserialize_signed_signal_value,
    SignalValue,
    SignedSignalValue,
};
use crate::runtime_value::RuntimeValue;

type SimValue = u128;

// ============================================================================
// IR Data Structures
// ============================================================================

/// Port direction
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    In,
    Out,
}

/// Port definition
#[derive(Debug, Clone, Deserialize)]
pub struct PortDef {
    pub name: String,
    pub direction: Direction,
    pub width: usize,
}

/// Wire/net definition
#[derive(Debug, Clone, Deserialize)]
pub struct NetDef {
    pub name: String,
    pub width: usize,
}

/// Register definition
#[derive(Debug, Clone, Deserialize)]
pub struct RegDef {
    pub name: String,
    pub width: usize,
    #[serde(default)]
    #[serde(deserialize_with = "deserialize_optional_signal_value")]
    pub reset_value: Option<SignalValue>,
}

/// Expression types (JSON deserialization)
#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ExprDef {
    Signal { name: String, width: usize },
    Literal {
        #[serde(deserialize_with = "deserialize_signed_signal_value")]
        value: SignedSignalValue,
        width: usize
    },
    ExprRef { id: usize, width: usize },
    #[serde(alias = "unary")]
    UnaryOp { op: String, operand: Box<ExprDef>, width: usize },
    #[serde(alias = "binary")]
    BinaryOp { op: String, left: Box<ExprDef>, right: Box<ExprDef>, width: usize },
    Mux { condition: Box<ExprDef>, when_true: Box<ExprDef>, when_false: Box<ExprDef>, width: usize },
    #[allow(dead_code)]
    Slice {
        base: Box<ExprDef>,
        #[serde(alias = "range_begin")]
        low: usize,
        #[serde(alias = "range_end")]
        high: usize,
        width: usize,
    },
    Concat { parts: Vec<ExprDef>, width: usize },
    Resize { expr: Box<ExprDef>, width: usize },
    #[serde(alias = "memory_read")]
    MemRead { memory: String, addr: Box<ExprDef>, width: usize },
}

/// Assignment (combinational)
#[derive(Debug, Clone, Deserialize)]
pub struct AssignDef {
    pub target: String,
    pub expr: ExprDef,
}

/// Sequential assignment
#[derive(Debug, Clone, Deserialize)]
pub struct SeqAssignDef {
    pub target: String,
    pub expr: ExprDef,
}

/// Process (sequential block)
#[derive(Debug, Clone, Deserialize)]
pub struct ProcessDef {
    #[allow(dead_code)]
    pub name: String,
    pub clock: Option<String>,
    pub clocked: bool,
    pub statements: Vec<SeqAssignDef>,
}

/// Memory definition
#[derive(Debug, Clone, Deserialize)]
pub struct MemoryDef {
    pub name: String,
    pub depth: usize,
    #[allow(dead_code)]
    pub width: usize,
    #[serde(default)]
    #[serde(deserialize_with = "deserialize_signal_values")]
    pub initial_data: Vec<SignalValue>,
}

/// Memory write port definition (synchronous)
#[derive(Debug, Clone, Deserialize)]
pub struct WritePortDef {
    pub memory: String,
    pub clock: String,
    pub addr: ExprDef,
    pub data: ExprDef,
    pub enable: ExprDef,
}

/// Complete module IR
#[derive(Debug, Clone, Deserialize)]
pub struct ModuleIR {
    #[allow(dead_code)]
    pub name: String,
    pub ports: Vec<PortDef>,
    pub nets: Vec<NetDef>,
    pub regs: Vec<RegDef>,
    #[serde(default)]
    pub exprs: Vec<ExprDef>,
    pub assigns: Vec<AssignDef>,
    pub processes: Vec<ProcessDef>,
    #[serde(default)]
    pub memories: Vec<MemoryDef>,
    #[serde(default)]
    pub write_ports: Vec<WritePortDef>,
}

#[derive(Default)]
struct RuntimeExprEvalCache {
    epoch: u32,
    marks: Vec<u32>,
    values: Vec<RuntimeValue>,
}

impl RuntimeExprEvalCache {
    fn new(expr_count: usize) -> Self {
        Self {
            epoch: 1,
            marks: vec![0; expr_count],
            values: vec![RuntimeValue::Narrow(0); expr_count],
        }
    }

    fn next_epoch(&mut self) {
        self.epoch = self.epoch.wrapping_add(1);
        if self.epoch == 0 {
            self.marks.fill(0);
            self.epoch = 1;
        }
    }

    fn get(&self, id: usize) -> Option<RuntimeValue> {
        if self.marks.get(id).copied() == Some(self.epoch) {
            self.values.get(id).cloned()
        } else {
            None
        }
    }

    fn store(&mut self, id: usize, value: RuntimeValue) {
        if let Some(mark) = self.marks.get_mut(id) {
            *mark = self.epoch;
        }
        if let Some(slot) = self.values.get_mut(id) {
            *slot = value;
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

#[path = "word_jit.rs"]
mod word_jit;
use word_jit::{JitCompiler, WordProgram};

// ============================================================================
// Core JIT Simulator
// ============================================================================

pub struct CoreSimulator {
    /// Signal values
    pub signals: Vec<u64>,
    /// Full-width signal values used by the runtime evaluator
    wide_signals: Vec<RuntimeValue>,
    /// Signal widths
    pub widths: Vec<usize>,
    /// Signal name to index mapping
    pub name_to_idx: HashMap<String, usize>,
    /// Input names
    pub input_names: Vec<String>,
    /// Output names
    pub output_names: Vec<String>,
    /// Total signal count
    signal_count: usize,
    /// Register count
    reg_count: usize,
    /// Next register values buffer
    pub next_regs: Vec<RuntimeValue>,
    /// Original combinational assignments for runtime evaluation
    comb_assigns: Vec<(usize, ExprDef)>,
    /// Sequential assignment target indices
    pub seq_targets: Vec<usize>,
    /// Original sequential assignment expressions for runtime sampling
    seq_exprs: Vec<ExprDef>,
    /// Shared expression pool for compact sequential expressions
    exprs: Vec<ExprDef>,
    /// Direct incoming reference count for each compact expr id
    expr_ref_use_counts: Vec<usize>,
    /// Per-pass memoization for compact expr evaluation on the runtime path
    runtime_expr_cache: RefCell<RuntimeExprEvalCache>,
    /// Clock signal index for each sequential assignment
    clock_domain_assigns: Vec<Vec<(usize, usize)>>,
    /// Unique clock signal indices
    pub clock_indices: Vec<usize>,
    /// Previous clock values (for edge detection)
    pub prev_clock_values: Vec<u64>,
    tick_rising_clocks: Vec<bool>,

    word_program: Option<WordProgram>,

    /// Runtime and host writes share full-width cells. Mirroring all cells on
    /// each evaluation would make every clock edge scale with memory depth.
    memory_arrays: Vec<Vec<RuntimeValue>>,
    memory_widths: Vec<usize>,
    memory_reset_arrays: Vec<Vec<RuntimeValue>>,
    /// Memory name to index mapping
    pub memory_name_to_idx: HashMap<String, usize>,
    /// Memory write ports
    write_ports: Vec<ResolvedWritePort>,

    /// Reset values for registers (signal index -> reset value)
    reset_values: Vec<(usize, RuntimeValue)>,
}

include!("../../common/runtime_clock.rs");

impl CoreSimulator {
    fn compute_expr_ref_use_counts(ir: &ModuleIR) -> Vec<usize> {
        let mut counts = vec![0usize; ir.exprs.len()];

        for expr in &ir.exprs {
            Self::accumulate_direct_expr_ref_uses(expr, &mut counts);
        }
        for assign in &ir.assigns {
            Self::accumulate_direct_expr_ref_uses(&assign.expr, &mut counts);
        }
        for process in &ir.processes {
            for stmt in &process.statements {
                Self::accumulate_direct_expr_ref_uses(&stmt.expr, &mut counts);
            }
        }
        for port in &ir.write_ports {
            Self::accumulate_direct_expr_ref_uses(&port.addr, &mut counts);
            Self::accumulate_direct_expr_ref_uses(&port.data, &mut counts);
            Self::accumulate_direct_expr_ref_uses(&port.enable, &mut counts);
        }

        counts
    }

    fn accumulate_direct_expr_ref_uses(expr: &ExprDef, counts: &mut [usize]) {
        match expr {
            ExprDef::Signal { .. } | ExprDef::Literal { .. } => {}
            ExprDef::ExprRef { id, .. } => {
                if let Some(count) = counts.get_mut(*id) {
                    *count += 1;
                }
            }
            ExprDef::UnaryOp { operand, .. } => Self::accumulate_direct_expr_ref_uses(operand, counts),
            ExprDef::BinaryOp { left, right, .. } => {
                Self::accumulate_direct_expr_ref_uses(left, counts);
                Self::accumulate_direct_expr_ref_uses(right, counts);
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => {
                Self::accumulate_direct_expr_ref_uses(condition, counts);
                Self::accumulate_direct_expr_ref_uses(when_true, counts);
                Self::accumulate_direct_expr_ref_uses(when_false, counts);
            }
            ExprDef::Slice { base, .. } => Self::accumulate_direct_expr_ref_uses(base, counts),
            ExprDef::Concat { parts, .. } => {
                for part in parts {
                    Self::accumulate_direct_expr_ref_uses(part, counts);
                }
            }
            ExprDef::Resize { expr, .. } => Self::accumulate_direct_expr_ref_uses(expr, counts),
            ExprDef::MemRead { addr, .. } => Self::accumulate_direct_expr_ref_uses(addr, counts),
        }
    }

    pub fn new(json: &str) -> Result<Self, String> {
        let ir: ModuleIR = parse_module(json, ExpressionStorage::Pooled)?;
        let expr_ref_use_counts = Self::compute_expr_ref_use_counts(&ir);
        let expr_count = ir.exprs.len();

        let mut signals = Vec::new();
        let mut widths = Vec::new();
        let mut name_to_idx = HashMap::new();
        let mut input_names = Vec::new();
        let mut output_names = Vec::new();

        // Build signal table - ports first
        for port in &ir.ports {
            let idx = signals.len();
            signals.push(0u64);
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
            signals.push(0u64);
            widths.push(net.width);
            name_to_idx.insert(net.name.clone(), idx);
        }

        // Registers (with reset values)
        let reg_count = ir.regs.len();
        let mut reset_values: Vec<(usize, RuntimeValue)> = Vec::new();
        for reg in &ir.regs {
            let idx = signals.len();
            let reset_val = reg.reset_value.unwrap_or(0) as SimValue;
            signals.push(reset_val as u64);
            widths.push(reg.width);
            name_to_idx.insert(reg.name.clone(), idx);
            if reset_val != 0 {
                reset_values.push((idx, RuntimeValue::from_u128(reset_val, reg.width)));
            }
        }

        let signal_count = signals.len();

        // Collect sequential assignments with clock domain information
        let mut seq_assigns: Vec<(String, ExprDef)> = Vec::new();
        let mut seq_targets = Vec::new();
        let mut seq_clocks = Vec::new();
        let mut clock_set: HashSet<usize> = HashSet::new();

        for process in &ir.processes {
            if !process.clocked {
                continue;
            }
            let clock_idx = process.clock.as_ref()
                .and_then(|clk_name| name_to_idx.get(clk_name).copied())
                .unwrap_or(0);
            clock_set.insert(clock_idx);

            for stmt in &process.statements {
                let target_idx = *name_to_idx.get(&stmt.target).unwrap_or(&0);
                seq_assigns.push((stmt.target.clone(), stmt.expr.clone()));
                seq_targets.push(target_idx);
                seq_clocks.push(clock_idx);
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
        let prev_clock_values = vec![0u64; clock_indices.len()];
        let mut clock_domain_assigns = vec![Vec::new(); clock_indices.len()];
        for (seq, clock) in seq_clocks.iter().enumerate() {
            let slot = clock_indices.binary_search(clock).expect("process clock");
            clock_domain_assigns[slot].push((seq, seq_targets[seq]));
        }

        let seq_exprs: Vec<ExprDef> = seq_assigns.iter().map(|(_, expr)| expr.clone()).collect();
        let next_regs = seq_targets
            .iter()
            .map(|&target_idx| RuntimeValue::zero(widths.get(target_idx).copied().unwrap_or(0)))
            .collect();

        // Build memory arrays
        let mut memory_arrays: Vec<Vec<RuntimeValue>> = Vec::new();
        let mut mem_name_to_idx: HashMap<String, usize> = HashMap::new();
        let mut mem_depths: Vec<usize> = Vec::new();
        let mut mem_widths: Vec<usize> = Vec::new();

        for (idx, mem) in ir.memories.iter().enumerate() {
            let mut data = vec![RuntimeValue::zero(mem.width); mem.depth];
            for (cell, &val) in data.iter_mut().zip(&mem.initial_data) {
                *cell = RuntimeValue::from_u128(val, mem.width);
            }
            memory_arrays.push(data);
            mem_name_to_idx.insert(mem.name.clone(), idx);
            mem_depths.push(mem.depth);
            mem_widths.push(mem.width);
        }

        let wide_signals: Vec<RuntimeValue> = signals.iter().enumerate()
            .map(|(idx, &value)| RuntimeValue::from_u128(value as SimValue, widths.get(idx).copied().unwrap_or(0)))
            .collect();
        let memory_reset_arrays = memory_arrays.clone();
        let mut compiler = JitCompiler::new(&ir.exprs)?;
        compiler.set_mappings(name_to_idx.clone(), widths.clone(), mem_name_to_idx.clone(), mem_depths.clone());
        let comb_assigns: Vec<(usize, ExprDef)> = compiler.compute_assignment_levels(&ir.assigns)
            .into_iter()
            .flatten()
            .filter_map(|assign_idx| {
                let assign = ir.assigns.get(assign_idx)?;
                name_to_idx.get(&assign.target).copied().map(|idx| (idx, assign.expr.clone()))
            })
            .collect();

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

        let word_program = compiler.compile(&ir, &seq_assigns, &memory_reset_arrays)?;
        if word_program.is_some() {
            memory_arrays.clear();
        }

        Ok(Self {
            signals,
            wide_signals,
            widths,
            name_to_idx,
            input_names,
            output_names,
            signal_count,
            reg_count,
            next_regs,
            comb_assigns,
            seq_targets,
            seq_exprs,
            exprs: ir.exprs.clone(),
            expr_ref_use_counts,
            runtime_expr_cache: RefCell::new(RuntimeExprEvalCache::new(expr_count)),
            clock_domain_assigns,
            clock_indices,
            tick_rising_clocks: vec![false; prev_clock_values.len()],
            prev_clock_values,
            word_program,
            memory_arrays,
            memory_widths: mem_widths,
            memory_reset_arrays,
            memory_name_to_idx: mem_name_to_idx,
            write_ports,
            reset_values,
        })
    }

    pub fn compute_mask(width: usize) -> SimValue {
        if width == 0 {
            0
        } else if width >= 128 {
            SimValue::MAX
        } else {
            (1u128 << width) - 1
        }
    }

    #[inline(always)]
    fn low_word(value: SimValue) -> u64 {
        (value & 0xFFFF_FFFF_FFFF_FFFF) as u64
    }

    fn signal_runtime_value(&self, idx: usize, width: usize) -> RuntimeValue {
        if self.word_program.is_some() {
            return RuntimeValue::from_u128(self.signals[idx] as SimValue, width);
        }
        self.wide_signals
            .get(idx)
            .cloned()
            .unwrap_or_else(|| RuntimeValue::zero(width))
            .mask(width)
    }

    fn store_signal_runtime_value(&mut self, idx: usize, width: usize, value: RuntimeValue) {
        let masked = value.mask(width);
        if idx < self.wide_signals.len() {
            self.wide_signals[idx] = masked.clone();
        }
        if idx < self.signals.len() {
            self.signals[idx] = Self::low_word(masked.low_u128());
        }
    }

    fn memory_runtime_value(&self, memory_idx: usize, width: usize, addr: usize) -> RuntimeValue {
        if let Some(program) = &self.word_program {
            return RuntimeValue::from_u128(program.memories[memory_idx][addr] as SimValue, width);
        }
        self.memory_arrays
            .get(memory_idx)
            .and_then(|mem| mem.get(addr))
            .cloned()
            .unwrap_or_else(|| RuntimeValue::zero(width))
            .mask(width)
    }

    fn store_memory_runtime_value(&mut self, memory_idx: usize, width: usize, addr: usize, value: RuntimeValue) {
        if let Some(program) = &mut self.word_program {
            program.memories[memory_idx][addr] = value.mask(width).low_u128() as u64;
        } else if let Some(cell) = self.memory_arrays.get_mut(memory_idx).and_then(|mem| mem.get_mut(addr)) {
            *cell = value.mask(width);
        }
    }

    pub(crate) fn write_memory_bytes(&mut self, memory_idx: usize, offset: usize, bytes: &[u8]) {
        let Some(mem) = self.memory_reset_arrays.get(memory_idx) else {
            return;
        };
        let depth = mem.len();
        if depth == 0 {
            return;
        }
        let width = self.memory_widths[memory_idx];
        for (i, &byte) in bytes.iter().enumerate() {
            self.store_memory_runtime_value(memory_idx, width, (offset + i) % depth, RuntimeValue::from_u128(byte as SimValue, width));
        }
    }

    #[inline(always)]
    pub fn peek_word_by_idx(&self, idx: usize, word_idx: usize) -> u64 {
        if idx >= self.wide_signals.len() {
            return 0;
        }
        let width = self.widths.get(idx).copied().unwrap_or(0);
        self.signal_runtime_value(idx, width).word(width, word_idx)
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

    fn sample_next_regs(&mut self) {
        if let Some(program) = &mut self.word_program {
            program.sample(&mut self.signals);
            return;
        }
        let cache = self.runtime_expr_cache.get_mut() as *mut RuntimeExprEvalCache;
        unsafe {
            (*cache).next_epoch();
            for (idx, expr) in self.seq_exprs.iter().enumerate() {
                self.next_regs[idx] = self.eval_expr_runtime_with_cache(expr, &mut *cache);
            }
        }
    }

    fn runtime_expr_width(expr: &ExprDef, widths: &[usize], name_to_idx: &HashMap<String, usize>) -> usize {
        match expr {
            ExprDef::Signal { name, width } => {
                name_to_idx.get(name).and_then(|&idx| widths.get(idx).copied()).unwrap_or(*width)
            }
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

    fn runtime_shift_amount(value: &RuntimeValue, width: usize) -> usize {
        if width > 128 && !value.high_words(width).iter().all(|word| *word == 0) {
            return usize::MAX;
        }

        let low = value.low_u128();
        if low > usize::MAX as u128 {
            usize::MAX
        } else {
            low as usize
        }
    }

    fn eval_expr_runtime_with_cache(
        &self,
        expr: &ExprDef,
        cache: &mut RuntimeExprEvalCache,
    ) -> RuntimeValue {
        match expr {
            ExprDef::Signal { name, width } => {
                let idx = self.name_to_idx.get(name).copied().unwrap_or(0);
                self.signal_runtime_value(idx, *width)
            }
            ExprDef::Literal { value, width } => RuntimeValue::from_signed_i128(*value, *width),
            ExprDef::ExprRef { id, width } => {
                let should_cache = self
                    .expr_ref_use_counts
                    .get(*id)
                    .copied()
                    .unwrap_or(0)
                    > 1;
                if should_cache {
                    if let Some(value) = cache.get(*id) {
                        return value;
                    }
                }
                let Some(expr) = self.exprs.get(*id) else {
                    return RuntimeValue::zero(*width);
                };
                let value = self.eval_expr_runtime_with_cache(expr, cache).resize(*width);
                if should_cache {
                    cache.store(*id, value.clone());
                }
                value
            }
            ExprDef::UnaryOp { op, operand, width } => {
                let src = self.eval_expr_runtime_with_cache(operand, cache);
                match op.as_str() {
                    "~" | "not" => RuntimeValue::from_u128(Self::compute_mask(*width), *width)
                        .bitxor(&src, *width),
                    "&" | "reduce_and" => {
                        let op_width = Self::runtime_expr_width(operand, &self.widths, &self.name_to_idx);
                        RuntimeValue::from_u128(if src.reduce_and(op_width) { 1 } else { 0 }, *width)
                    }
                    "|" | "reduce_or" => RuntimeValue::from_u128(if src.is_zero() { 0 } else { 1 }, *width),
                    "^" | "reduce_xor" => RuntimeValue::from_u128(src.reduce_xor(), *width),
                    _ => src.mask(*width),
                }
            }
            ExprDef::BinaryOp { op, left, right, width } => {
                let l = self.eval_expr_runtime_with_cache(left, cache);
                let r = self.eval_expr_runtime_with_cache(right, cache);
                match op.as_str() {
                    "&" => l.bitand(&r, *width),
                    "|" => l.bitor(&r, *width),
                    "^" => l.bitxor(&r, *width),
                    "+" => l.add(&r, *width),
                    "-" => l.sub(&r, *width),
                    "*" => l.mul(&r, *width),
                    "/" => {
                        let lhs = l.low_u128();
                        let rhs = r.low_u128();
                        RuntimeValue::from_u128(if rhs == 0 { 0 } else { lhs / rhs }, *width)
                    }
                    "%" => {
                        let lhs = l.low_u128();
                        let rhs = r.low_u128();
                        RuntimeValue::from_u128(if rhs == 0 { 0 } else { lhs % rhs }, *width)
                    }
                    "<<" => {
                        let shift = Self::runtime_shift_amount(&r, Self::runtime_expr_width(right, &self.widths, &self.name_to_idx));
                        if shift == usize::MAX { RuntimeValue::zero(*width) } else { l.shl(shift, *width) }
                    }
                    ">>" => {
                        let shift = Self::runtime_shift_amount(&r, Self::runtime_expr_width(right, &self.widths, &self.name_to_idx));
                        if shift == usize::MAX { RuntimeValue::zero(*width) } else { l.shr(shift, *width) }
                    }
                    "==" => RuntimeValue::from_u128((l.cmp_unsigned(&r, Self::runtime_expr_width(left, &self.widths, &self.name_to_idx).max(Self::runtime_expr_width(right, &self.widths, &self.name_to_idx))) == std::cmp::Ordering::Equal) as u128, *width),
                    "!=" => RuntimeValue::from_u128((l.cmp_unsigned(&r, Self::runtime_expr_width(left, &self.widths, &self.name_to_idx).max(Self::runtime_expr_width(right, &self.widths, &self.name_to_idx))) != std::cmp::Ordering::Equal) as u128, *width),
                    "<" => RuntimeValue::from_u128((l.cmp_unsigned(&r, Self::runtime_expr_width(left, &self.widths, &self.name_to_idx).max(Self::runtime_expr_width(right, &self.widths, &self.name_to_idx))) == std::cmp::Ordering::Less) as u128, *width),
                    ">" => RuntimeValue::from_u128((l.cmp_unsigned(&r, Self::runtime_expr_width(left, &self.widths, &self.name_to_idx).max(Self::runtime_expr_width(right, &self.widths, &self.name_to_idx))) == std::cmp::Ordering::Greater) as u128, *width),
                    "<=" | "le" => RuntimeValue::from_u128((l.cmp_unsigned(&r, Self::runtime_expr_width(left, &self.widths, &self.name_to_idx).max(Self::runtime_expr_width(right, &self.widths, &self.name_to_idx))) != std::cmp::Ordering::Greater) as u128, *width),
                    ">=" => RuntimeValue::from_u128((l.cmp_unsigned(&r, Self::runtime_expr_width(left, &self.widths, &self.name_to_idx).max(Self::runtime_expr_width(right, &self.widths, &self.name_to_idx))) != std::cmp::Ordering::Less) as u128, *width),
                    _ => l.mask(*width),
                }
            }
            ExprDef::Mux { condition, when_true, when_false, width } => {
                let cond = self.eval_expr_runtime_with_cache(condition, cache);
                let selected = if cond.is_zero() {
                    self.eval_expr_runtime_with_cache(when_false, cache)
                } else {
                    self.eval_expr_runtime_with_cache(when_true, cache)
                };
                selected.mask(*width)
            }
            ExprDef::Slice { base, low, width, .. } => {
                let base_val = self.eval_expr_runtime_with_cache(base, cache);
                base_val.slice(*low, *width)
            }
            ExprDef::Concat { parts, width } => RuntimeValue::concat(
                parts.iter().map(|part| {
                    let part_width = Self::runtime_expr_width(part, &self.widths, &self.name_to_idx);
                    let value = self.eval_expr_runtime_with_cache(part, cache);
                    (value, part_width)
                }),
                *width,
            ),
            ExprDef::Resize { expr, width } => self.eval_expr_runtime_with_cache(expr, cache).resize(*width),
            ExprDef::MemRead { memory, addr, width } => {
                let Some(&memory_idx) = self.memory_name_to_idx.get(memory) else {
                    return RuntimeValue::zero(*width);
                };
                let Some(mem) = self.memory_reset_arrays.get(memory_idx) else {
                    return RuntimeValue::zero(*width);
                };
                if mem.is_empty() {
                    return RuntimeValue::zero(*width);
                }
                let addr_val = self.eval_expr_runtime_with_cache(addr, cache).low_u128() as usize % mem.len();
                self.memory_runtime_value(memory_idx, *width, addr_val)
            }
        }
    }

    fn eval_expr_runtime(&self, expr: &ExprDef) -> RuntimeValue {
        let mut cache = RuntimeExprEvalCache::new(self.exprs.len());
        cache.next_epoch();
        self.eval_expr_runtime_with_cache(expr, &mut cache)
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

    pub fn poke(&mut self, name: &str, value: u64) -> Result<(), String> {
        self.poke_wide(name, value as SimValue)
    }

    pub fn poke_wide(&mut self, name: &str, value: SimValue) -> Result<(), String> {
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
        Ok(Self::low_word(self.peek_wide(name)?))
    }

    pub fn peek_wide(&self, name: &str) -> Result<SimValue, String> {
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
        self.poke_wide_by_idx(idx, value as SimValue);
    }

    #[inline(always)]
    pub fn poke_wide_by_idx(&mut self, idx: usize, value: SimValue) {
        if idx < self.wide_signals.len() {
            let width = self.widths.get(idx).copied().unwrap_or(0);
            self.store_signal_runtime_value(idx, width, RuntimeValue::from_u128(value, width));
        }
    }

    #[inline(always)]
    pub fn peek_by_idx(&self, idx: usize) -> u64 {
        Self::low_word(self.peek_wide_by_idx(idx))
    }

    #[inline(always)]
    pub fn peek_wide_by_idx(&self, idx: usize) -> SimValue {
        if idx < self.signals.len() {
            let width = self.widths.get(idx).copied().unwrap_or(0);
            self.signal_runtime_value(idx, width).low_u128()
        } else {
            0
        }
    }

    pub fn get_signal_idx(&self, name: &str) -> Option<usize> {
        self.name_to_idx.get(name).copied()
    }

    fn sync_wide_from_low_views(&mut self) {
        for (idx, &value) in self.signals.iter().enumerate() {
            if idx < self.wide_signals.len() && self.widths.get(idx).copied().unwrap_or(0) <= 64 {
                self.wide_signals[idx] = RuntimeValue::from_u128(value as SimValue, self.widths[idx]);
            }
        }
    }

    fn sync_low_views_from_wide(&mut self) {
        for (idx, value) in self.wide_signals.iter().enumerate() {
            if idx < self.signals.len() {
                self.signals[idx] = Self::low_word(value.low_u128());
            }
        }
    }

    #[inline(always)]
    fn evaluate_no_clock_capture(&mut self) {
        if let Some(program) = &self.word_program {
            program.evaluate(&mut self.signals);
            return;
        }
        self.sync_wide_from_low_views();
        let cache = self.runtime_expr_cache.get_mut() as *mut RuntimeExprEvalCache;
        unsafe {
            (*cache).next_epoch();
            for idx in 0..self.comb_assigns.len() {
                let (target_idx, expr) = &self.comb_assigns[idx];
                let width = self.widths[*target_idx];
                let value = self.eval_expr_runtime_with_cache(expr, &mut *cache);
                self.store_signal_runtime_value(*target_idx, width, value);
            }
        }
    }

    #[inline(always)]
    pub fn evaluate(&mut self) {
        self.evaluate_no_clock_capture();

        // Mirror compiler semantics so direct low-phase evaluate() calls record
        // the current clock levels for the next tick() edge check.
        for (i, &clk_idx) in self.clock_indices.iter().enumerate() {
            self.prev_clock_values[i] = self.signals[clk_idx];
        }
    }

    #[inline(always)]
    pub fn tick(&mut self) {
        self.tick_scheduled();
    }

    fn settle_combinational(&mut self) {
        self.evaluate_no_clock_capture();
    }

    fn commit_sample(&mut self, seq: usize, target: usize) {
        if let Some(program) = &self.word_program {
            self.signals[target] = program.next[seq];
        } else {
            self.store_signal_runtime_value(target, self.widths[target], self.next_regs[seq].clone());
        }
    }

    pub fn reset(&mut self) {
        for val in self.signals.iter_mut() {
            *val = 0;
        }
        for (idx, val) in self.wide_signals.iter_mut().enumerate() {
            *val = RuntimeValue::zero(self.widths.get(idx).copied().unwrap_or(0));
        }
        for (idx, reset_val) in self.reset_values.clone() {
            self.wide_signals[idx] = reset_val;
        }
        for val in self.prev_clock_values.iter_mut() {
            *val = 0;
        }
        if let Some(program) = &mut self.word_program {
            for (mem, initial) in program.memories.iter_mut().zip(&self.memory_reset_arrays) {
                for (word, value) in mem.iter_mut().zip(initial) {
                    *word = value.low_u128() as u64;
                }
            }
        } else {
            for (mem, initial) in self.memory_arrays.iter_mut().zip(&self.memory_reset_arrays) {
                mem.clone_from(initial);
            }
        }
        self.sync_low_views_from_wide();
    }

    pub fn run_ticks(&mut self, n: usize) {
        for _ in 0..n {
            self.tick();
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
    fn compiles_pooled_word_operations_and_handles_wide_shift_counts() {
        let payload = json!({
            "circt_json_version": 1,
            "modules": [{
                "name": "shift",
                "ports": [
                    {"name": "data", "direction": "in", "width": 64},
                    {"name": "distance", "direction": "in", "width": 16},
                    {"name": "result", "direction": "out", "width": 64}
                ],
                "nets": [{"name": "wire", "width": 64}],
                "regs": [], "processes": [], "instances": [], "memories": [],
                "assigns": [
                    {"target": "result", "expr": {"kind": "expr_ref", "id": 0, "width": 64}},
                    {"target": "wire", "expr": {"kind": "signal", "name": "data", "width": 64}}
                ],
                "exprs": [{"kind": "binary", "op": ">>", "width": 64,
                    "left": {"kind": "signal", "name": "wire", "width": 64},
                    "right": {"kind": "signal", "name": "distance", "width": 16}}]
            }]
        });
        let mut sim = CoreSimulator::new(&payload.to_string()).unwrap();
        assert!(sim.word_program.is_some());
        for (distance, expected) in [(0, u64::MAX), (63, 1), (64, 0), (256, 0)] {
            sim.poke("data", u64::MAX).unwrap();
            sim.poke("distance", distance).unwrap();
            sim.evaluate();
            assert_eq!(sim.peek("result").unwrap(), expected);
        }
    }

    #[test]
    fn memory_preserves_high_bits_across_evaluation_host_writes_and_reset() {
        let initial = 1u128 << 70;
        let payload = json!({
            "circt_json_version": 1,
            "modules": [{
                "name": "wide_memory", "ports": [], "nets": [], "regs": [],
                "assigns": [], "processes": [], "instances": [],
                "memories": [{
                    "name": "mem", "width": 80, "depth": 3,
                    "initial_data": [initial.to_string(), initial.to_string()]
                }],
                "write_ports": [], "sync_read_ports": [], "parameters": {}
            }]
        }).to_string();
        let mut sim = CoreSimulator::new(&payload).unwrap();
        sim.evaluate();
        assert_eq!(sim.memory_runtime_value(0, 80, 0).low_u128(), initial);

        sim.write_memory_bytes(0, 2, &[42, 75]);
        sim.tick();
        assert_eq!(sim.memory_runtime_value(0, 80, 2).low_u128(), 42);
        assert_eq!(sim.memory_runtime_value(0, 80, 0).low_u128(), 75);
        assert_eq!(sim.memory_runtime_value(0, 80, 1).low_u128(), initial);

        sim.reset();
        assert_eq!(sim.memory_runtime_value(0, 80, 0).low_u128(), initial);
        assert_eq!(sim.memory_runtime_value(0, 80, 2).low_u128(), 0);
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
        assert!(matches!(when_true.as_ref(), ExprDef::Literal { value: 0, width: 4 }));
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
