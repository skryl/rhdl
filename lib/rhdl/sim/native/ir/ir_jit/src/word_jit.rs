//! Native word-sized lowering of the normalized CIRCT operation graph.
use super::{AssignDef, ExprDef, ModuleIR, RuntimeValue};
use cranelift::prelude::*;
use cranelift_jit::{JITBuilder, JITModule};
use cranelift_module::{Linkage, Module};
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::mem;

type EvaluateFn = unsafe extern "C" fn(*mut u64, *const *const u64);

type TickFn = unsafe extern "C" fn(*mut u64, *mut u64, *const *const u64);

pub(super) struct JitCompiler<'a> {
    exprs: &'a [ExprDef],
    memo: RefCell<HashMap<usize, Value>>,
    /// Cranelift JIT module
    module: JITModule,
    /// Signal name to index mapping
    pub name_to_idx: HashMap<String, usize>,
    /// Signal widths
    pub widths: Vec<usize>,
    /// Memory name to index mapping
    mem_name_to_idx: HashMap<String, usize>,
    /// Memory depths (for bounds checking)
    mem_depths: Vec<usize>,
}

impl<'a> JitCompiler<'a> {
    pub fn new(exprs: &'a [ExprDef]) -> Result<Self, String> {
        let mut flag_builder = settings::builder();
        flag_builder
            .set("opt_level", "speed")
            .map_err(|e| e.to_string())?;
        flag_builder
            .set("is_pic", "false")
            .map_err(|e| e.to_string())?;

        let isa_builder = cranelift_native::builder()
            .map_err(|e| format!("Failed to create ISA builder: {}", e))?;
        let isa = isa_builder
            .finish(settings::Flags::new(flag_builder))
            .map_err(|e| format!("Failed to create ISA: {}", e))?;

        let builder = JITBuilder::with_isa(isa, cranelift_module::default_libcall_names());
        let module = JITModule::new(builder);

        Ok(Self {
            module,
            exprs,
            memo: RefCell::new(HashMap::new()),
            name_to_idx: HashMap::new(),
            widths: Vec::new(),
            mem_name_to_idx: HashMap::new(),
            mem_depths: Vec::new(),
        })
    }

    pub fn set_mappings(
        &mut self,
        name_to_idx: HashMap<String, usize>,
        widths: Vec<usize>,
        mem_name_to_idx: HashMap<String, usize>,
        mem_depths: Vec<usize>,
    ) {
        self.name_to_idx = name_to_idx;
        self.widths = widths;
        self.mem_name_to_idx = mem_name_to_idx;
        self.mem_depths = mem_depths;
    }

    fn compile_mask(width: usize) -> u64 {
        if width == 0 {
            0
        } else if width >= 64 {
            u64::MAX
        } else {
            (1u64 << width) - 1
        }
    }

    fn emit_const(builder: &mut FunctionBuilder, value: u64) -> cranelift::prelude::Value {
        builder.ins().iconst(types::I64, value as i64)
    }

    /// Compile an expression, returning the Cranelift value
    fn compile_expr(
        &self,
        builder: &mut FunctionBuilder,
        expr: &ExprDef,
        signals_ptr: cranelift::prelude::Value,
        mem_ptrs: &[cranelift::prelude::Value],
    ) -> cranelift::prelude::Value {
        let pointer_type = builder.func.dfg.value_type(signals_ptr);
        match expr {
            ExprDef::Signal { name, .. } => {
                let idx = self.name_to_idx[name];
                let offset = (idx * std::mem::size_of::<u64>()) as i32;
                builder
                    .ins()
                    .load(types::I64, MemFlags::trusted(), signals_ptr, offset)
            }
            ExprDef::Literal { value, width } => {
                let mask = Self::compile_mask(*width);
                let masked = (*value as i128 as u64) & mask;
                Self::emit_const(builder, masked)
            }
            ExprDef::ExprRef { id, width } => {
                if let Some(&v) = self.memo.borrow().get(id) {
                    return builder.ins().band_imm(v, Self::compile_mask(*width) as i64);
                }
                let v = self.compile_expr(builder, &self.exprs[*id], signals_ptr, mem_ptrs);
                self.memo.borrow_mut().insert(*id, v);
                builder.ins().band_imm(v, Self::compile_mask(*width) as i64)
            }
            ExprDef::UnaryOp { op, operand, width } => {
                let src = self.compile_expr(builder, operand, signals_ptr, mem_ptrs);
                let mask = Self::compile_mask(*width);
                let mask_val = Self::emit_const(builder, mask);

                match op.as_str() {
                    "~" | "not" => {
                        let not_val = builder.ins().bnot(src);
                        builder.ins().band(not_val, mask_val)
                    }
                    "&" | "reduce_and" => {
                        let op_width = Self::expr_width(operand, &self.widths, &self.name_to_idx);
                        let op_mask = Self::compile_mask(op_width);
                        let op_mask_val = Self::emit_const(builder, op_mask);
                        let masked = builder.ins().band(src, op_mask_val);
                        let cmp = builder.ins().icmp(IntCC::Equal, masked, op_mask_val);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    "|" | "reduce_or" => {
                        let zero = builder.ins().iconst(types::I64, 0);
                        let cmp = builder.ins().icmp(IntCC::NotEqual, src, zero);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    "^" | "reduce_xor" => {
                        let popcnt = builder.ins().popcnt(src);
                        let one = builder.ins().iconst(types::I64, 1);
                        builder.ins().band(popcnt, one)
                    }
                    _ => src,
                }
            }
            ExprDef::BinaryOp {
                op,
                left,
                right,
                width,
            } => {
                let l = self.compile_expr(builder, left, signals_ptr, mem_ptrs);
                let r = self.compile_expr(builder, right, signals_ptr, mem_ptrs);
                let mask = Self::compile_mask(*width);
                let mask_val = Self::emit_const(builder, mask);

                let result = match op.as_str() {
                    "&" => builder.ins().band(l, r),
                    "|" => builder.ins().bor(l, r),
                    "^" => builder.ins().bxor(l, r),
                    "+" => builder.ins().iadd(l, r),
                    "-" => builder.ins().isub(l, r),
                    "*" => builder.ins().imul(l, r),
                    "/" => {
                        let zero = builder.ins().iconst(types::I64, 0);
                        let one = builder.ins().iconst(types::I64, 1);
                        let is_zero = builder.ins().icmp(IntCC::Equal, r, zero);
                        let safe_r = builder.ins().select(is_zero, one, r);
                        let div_result = builder.ins().udiv(l, safe_r);
                        builder.ins().select(is_zero, zero, div_result)
                    }
                    "%" => {
                        let zero = builder.ins().iconst(types::I64, 0);
                        let one = builder.ins().iconst(types::I64, 1);
                        let is_zero = builder.ins().icmp(IntCC::Equal, r, zero);
                        let safe_r = builder.ins().select(is_zero, one, r);
                        let mod_result = builder.ins().urem(l, safe_r);
                        builder.ins().select(is_zero, zero, mod_result)
                    }
                    "<<" | ">>" => {
                        // Machine shifts wrap the count. HDL shifts saturate to zero.
                        let in_range = builder.ins().icmp_imm(IntCC::UnsignedLessThan, r, 64);
                        let value = if op == "<<" {
                            builder.ins().ishl(l, r)
                        } else {
                            builder.ins().ushr(l, r)
                        };
                        let zero = builder.ins().iconst(types::I64, 0);
                        builder.ins().select(in_range, value, zero)
                    }
                    "==" => {
                        let cmp = builder.ins().icmp(IntCC::Equal, l, r);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    "!=" => {
                        let cmp = builder.ins().icmp(IntCC::NotEqual, l, r);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    "<" => {
                        let cmp = builder.ins().icmp(IntCC::UnsignedLessThan, l, r);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    ">" => {
                        let cmp = builder.ins().icmp(IntCC::UnsignedGreaterThan, l, r);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    "<=" | "le" => {
                        let cmp = builder.ins().icmp(IntCC::UnsignedLessThanOrEqual, l, r);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    ">=" => {
                        let cmp = builder.ins().icmp(IntCC::UnsignedGreaterThanOrEqual, l, r);
                        builder.ins().uextend(types::I64, cmp)
                    }
                    _ => l,
                };

                builder.ins().band(result, mask_val)
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                width,
            } => {
                let cond = self.compile_expr(builder, condition, signals_ptr, mem_ptrs);
                let t = self.compile_expr(builder, when_true, signals_ptr, mem_ptrs);
                let f = self.compile_expr(builder, when_false, signals_ptr, mem_ptrs);

                let zero = builder.ins().iconst(types::I64, 0);
                let cond_bool = builder.ins().icmp(IntCC::NotEqual, cond, zero);
                let result = builder.ins().select(cond_bool, t, f);

                let mask = Self::compile_mask(*width);
                let mask_val = Self::emit_const(builder, mask);
                builder.ins().band(result, mask_val)
            }
            ExprDef::Slice {
                base, low, width, ..
            } => {
                let src = self.compile_expr(builder, base, signals_ptr, mem_ptrs);
                let mask = Self::compile_mask(*width);
                let mask_val = Self::emit_const(builder, mask);
                if *low >= 64 {
                    return builder.ins().iconst(types::I64, 0);
                }
                let shift = builder.ins().iconst(types::I8, *low as i64);
                let shifted = builder.ins().ushr(src, shift);
                builder.ins().band(shifted, mask_val)
            }
            ExprDef::Concat { parts, width } => {
                let mut result = builder.ins().iconst(types::I64, 0);
                let mut shift_acc = 0u8;

                for part in parts.iter().rev() {
                    if shift_acc >= 64 {
                        break;
                    }
                    let part_val = self.compile_expr(builder, part, signals_ptr, mem_ptrs);
                    let part_width = Self::expr_width(part, &self.widths, &self.name_to_idx);
                    let part_mask = Self::compile_mask(part_width);
                    let mask_val = Self::emit_const(builder, part_mask);
                    let masked = builder.ins().band(part_val, mask_val);

                    if shift_acc > 0 {
                        let shift = builder.ins().iconst(types::I8, shift_acc as i64);
                        let shifted = builder.ins().ishl(masked, shift);
                        result = builder.ins().bor(result, shifted);
                    } else {
                        result = builder.ins().bor(result, masked);
                    }

                    shift_acc = shift_acc.saturating_add(part_width.min(128) as u8);
                }

                let final_mask = Self::compile_mask(*width);
                let final_mask_val = Self::emit_const(builder, final_mask);
                builder.ins().band(result, final_mask_val)
            }
            ExprDef::Resize { expr, width } => {
                let src = self.compile_expr(builder, expr, signals_ptr, mem_ptrs);
                let mask = Self::compile_mask(*width);
                let mask_val = Self::emit_const(builder, mask);
                builder.ins().band(src, mask_val)
            }
            ExprDef::MemRead {
                memory,
                addr,
                width,
            } => {
                let mem_idx = *self.mem_name_to_idx.get(memory).unwrap_or(&0);
                let depth = self.mem_depths.get(mem_idx).copied().unwrap_or(256);

                let addr_val = self.compile_expr(builder, addr, signals_ptr, mem_ptrs);

                if mem_idx < mem_ptrs.len() {
                    let mem_ptr = mem_ptrs[mem_idx];

                    let depth_val = Self::emit_const(builder, depth as u64);
                    let bounded_addr = builder.ins().urem(addr_val, depth_val);

                    let elem_size = Self::emit_const(builder, std::mem::size_of::<u64>() as u64);
                    let byte_offset = builder.ins().imul(bounded_addr, elem_size);
                    let byte_offset_ptr = if pointer_type == types::I64 {
                        byte_offset
                    } else {
                        builder.ins().ireduce(pointer_type, byte_offset)
                    };

                    let elem_ptr = builder.ins().iadd(mem_ptr, byte_offset_ptr);

                    let loaded = builder
                        .ins()
                        .load(types::I64, MemFlags::trusted(), elem_ptr, 0);

                    let mask = Self::compile_mask(*width);
                    let mask_val = Self::emit_const(builder, mask);
                    builder.ins().band(loaded, mask_val)
                } else {
                    builder.ins().iconst(types::I64, 0)
                }
            }
        }
    }

    fn expr_width(expr: &ExprDef, widths: &[usize], name_to_idx: &HashMap<String, usize>) -> usize {
        match expr {
            ExprDef::Signal { name, width } => name_to_idx
                .get(name)
                .and_then(|&idx| widths.get(idx).copied())
                .unwrap_or(*width),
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

    /// Extract signal indices that an expression depends on
    fn expr_dependencies(&self, expr: &ExprDef) -> HashSet<usize> {
        let mut deps = HashSet::new();
        self.collect_expr_deps(expr, &mut deps, &mut HashSet::new());
        deps
    }

    fn collect_expr_deps(
        &self,
        expr: &ExprDef,
        deps: &mut HashSet<usize>,
        visited: &mut HashSet<usize>,
    ) {
        match expr {
            ExprDef::Signal { name, .. } => {
                if let Some(&idx) = self.name_to_idx.get(name) {
                    deps.insert(idx);
                }
            }
            ExprDef::Literal { .. } => {}
            ExprDef::ExprRef { id, .. } => {
                if visited.insert(*id) {
                    self.collect_expr_deps(&self.exprs[*id], deps, visited);
                }
            }
            ExprDef::UnaryOp { operand, .. } => {
                self.collect_expr_deps(operand, deps, visited);
            }
            ExprDef::BinaryOp { left, right, .. } => {
                self.collect_expr_deps(left, deps, visited);
                self.collect_expr_deps(right, deps, visited);
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => {
                self.collect_expr_deps(condition, deps, visited);
                self.collect_expr_deps(when_true, deps, visited);
                self.collect_expr_deps(when_false, deps, visited);
            }
            ExprDef::Slice { base, .. } => {
                self.collect_expr_deps(base, deps, visited);
            }
            ExprDef::Concat { parts, .. } => {
                for part in parts {
                    self.collect_expr_deps(part, deps, visited);
                }
            }
            ExprDef::Resize { expr, .. } => {
                self.collect_expr_deps(expr, deps, visited);
            }
            ExprDef::MemRead { addr, .. } => {
                self.collect_expr_deps(addr, deps, visited);
            }
        }
    }

    /// Group assignments into levels based on dependencies (topological sort)
    pub(super) fn compute_assignment_levels(&self, assigns: &[AssignDef]) -> Vec<Vec<usize>> {
        let n = assigns.len();

        let mut target_to_assigns: HashMap<usize, Vec<usize>> = HashMap::new();
        for (i, assign) in assigns.iter().enumerate() {
            if let Some(&idx) = self.name_to_idx.get(&assign.target) {
                target_to_assigns
                    .entry(idx)
                    .or_insert_with(Vec::new)
                    .push(i);
            }
        }

        let mut assign_deps: Vec<HashSet<usize>> = Vec::with_capacity(n);
        for assign in assigns {
            let signal_deps = self.expr_dependencies(&assign.expr);
            let mut deps = HashSet::new();
            for sig_idx in signal_deps {
                if let Some(assign_indices) = target_to_assigns.get(&sig_idx) {
                    for &assign_idx in assign_indices {
                        deps.insert(assign_idx);
                    }
                }
            }
            assign_deps.push(deps);
        }

        let mut levels: Vec<Vec<usize>> = Vec::new();
        let mut assigned_level: Vec<Option<usize>> = vec![None; n];

        loop {
            let mut made_progress = false;
            for i in 0..n {
                if assigned_level[i].is_some() {
                    continue;
                }
                let mut max_dep_level = None;
                let mut all_deps_ready = true;
                for &dep_idx in &assign_deps[i] {
                    if dep_idx == i {
                        continue;
                    }
                    match assigned_level[dep_idx] {
                        Some(lvl) => {
                            max_dep_level = Some(max_dep_level.map_or(lvl, |m: usize| m.max(lvl)));
                        }
                        None => {
                            all_deps_ready = false;
                            break;
                        }
                    }
                }
                if all_deps_ready {
                    let my_level = max_dep_level.map_or(0, |l| l + 1);
                    assigned_level[i] = Some(my_level);
                    while levels.len() <= my_level {
                        levels.push(Vec::new());
                    }
                    levels[my_level].push(i);
                    made_progress = true;
                }
            }
            if !made_progress {
                let last_level = levels.len();
                for i in 0..n {
                    if assigned_level[i].is_none() {
                        if levels.len() <= last_level {
                            levels.push(Vec::new());
                        }
                        levels[last_level].push(i);
                    }
                }
                break;
            }
            if assigned_level.iter().all(|l| l.is_some()) {
                break;
            }
        }

        levels
    }

    /// Compile the evaluate function
    fn compile_evaluate(
        &mut self,
        assigns: &[AssignDef],
        num_memories: usize,
    ) -> Result<EvaluateFn, String> {
        let mut ctx = self.module.make_context();
        let pointer_type = self.module.target_config().pointer_type();

        let mut sig = self.module.make_signature();
        sig.params.push(AbiParam::new(pointer_type));
        sig.params.push(AbiParam::new(pointer_type));

        ctx.func.signature = sig;

        let func_id = self
            .module
            .declare_function("evaluate", Linkage::Export, &ctx.func.signature)
            .map_err(|e| e.to_string())?;

        let mut builder_ctx = FunctionBuilderContext::new();
        let mut builder = FunctionBuilder::new(&mut ctx.func, &mut builder_ctx);

        let entry_block = builder.create_block();
        builder.append_block_params_for_function_params(entry_block);
        builder.switch_to_block(entry_block);
        builder.seal_block(entry_block);

        let signals_ptr = builder.block_params(entry_block)[0];
        let mem_ptrs_base = builder.block_params(entry_block)[1];

        let mut mem_ptrs: Vec<cranelift::prelude::Value> = Vec::new();
        for i in 0..num_memories {
            let offset = (i * std::mem::size_of::<*const u64>()) as i32;
            let mem_ptr =
                builder
                    .ins()
                    .load(pointer_type, MemFlags::trusted(), mem_ptrs_base, offset);
            mem_ptrs.push(mem_ptr);
        }

        let levels = self.compute_assignment_levels(assigns);
        for level in &levels {
            for &assign_idx in level {
                let assign = &assigns[assign_idx];
                let target_idx = match self.name_to_idx.get(&assign.target) {
                    Some(&idx) => idx,
                    None => continue,
                };
                self.memo.borrow_mut().clear();
                let value = self.compile_expr(&mut builder, &assign.expr, signals_ptr, &mem_ptrs);
                let value = builder
                    .ins()
                    .band_imm(value, Self::compile_mask(self.widths[target_idx]) as i64);

                let offset = (target_idx * std::mem::size_of::<u64>()) as i32;
                builder
                    .ins()
                    .store(MemFlags::trusted(), value, signals_ptr, offset);
            }
        }

        builder.ins().return_(&[]);
        builder.finalize();

        self.module
            .define_function(func_id, &mut ctx)
            .map_err(|e| e.to_string())?;
        self.module.clear_context(&mut ctx);
        self.module
            .finalize_definitions()
            .map_err(|e| e.to_string())?;

        let code_ptr = self.module.get_finalized_function(func_id);
        Ok(unsafe { mem::transmute::<*const u8, EvaluateFn>(code_ptr) })
    }

    /// Compile sequential assignment sampling function
    fn compile_seq_sample(
        &mut self,
        seq_assigns: &[(String, ExprDef)],
        num_memories: usize,
    ) -> Result<TickFn, String> {
        let mut ctx = self.module.make_context();
        let pointer_type = self.module.target_config().pointer_type();

        let mut sig = self.module.make_signature();
        sig.params.push(AbiParam::new(pointer_type));
        sig.params.push(AbiParam::new(pointer_type));
        sig.params.push(AbiParam::new(pointer_type));

        ctx.func.signature = sig;

        let func_id = self
            .module
            .declare_function("seq_sample", Linkage::Export, &ctx.func.signature)
            .map_err(|e| e.to_string())?;

        let mut builder_ctx = FunctionBuilderContext::new();
        let mut builder = FunctionBuilder::new(&mut ctx.func, &mut builder_ctx);

        let entry_block = builder.create_block();
        builder.append_block_params_for_function_params(entry_block);
        builder.switch_to_block(entry_block);
        builder.seal_block(entry_block);

        let signals_ptr = builder.block_params(entry_block)[0];
        let next_regs_ptr = builder.block_params(entry_block)[1];
        let mem_ptrs_base = builder.block_params(entry_block)[2];

        let mut mem_ptrs: Vec<cranelift::prelude::Value> = Vec::new();
        for i in 0..num_memories {
            let offset = (i * std::mem::size_of::<*const u64>()) as i32;
            let mem_ptr =
                builder
                    .ins()
                    .load(pointer_type, MemFlags::trusted(), mem_ptrs_base, offset);
            mem_ptrs.push(mem_ptr);
        }

        self.memo.borrow_mut().clear();
        for (i, (target, expr)) in seq_assigns.iter().enumerate() {
            let value = self.compile_expr(&mut builder, expr, signals_ptr, &mem_ptrs);
            let width = self.widths[self.name_to_idx[target]];
            let value = builder
                .ins()
                .band_imm(value, Self::compile_mask(width) as i64);
            let offset = (i * std::mem::size_of::<u64>()) as i32;
            builder
                .ins()
                .store(MemFlags::trusted(), value, next_regs_ptr, offset);
        }

        builder.ins().return_(&[]);
        builder.finalize();

        self.module
            .define_function(func_id, &mut ctx)
            .map_err(|e| e.to_string())?;
        self.module.clear_context(&mut ctx);
        self.module
            .finalize_definitions()
            .map_err(|e| e.to_string())?;

        let code_ptr = self.module.get_finalized_function(func_id);
        Ok(unsafe { mem::transmute::<*const u8, TickFn>(code_ptr) })
    }
}

/// The generated functions access fixed-size word buffers by index. Keep the
/// executable allocation and all memory backing stores alive for their calls.
pub(super) struct WordProgram {
    module: Option<JITModule>,
    evaluate_fn: EvaluateFn,
    sample_fn: TickFn,
    pub next: Vec<u64>,
    pub memories: Vec<Vec<u64>>,
    pointers: Vec<*const u64>,
}

impl Drop for WordProgram {
    fn drop(&mut self) {
        // Neither function pointer escapes the program.
        if let Some(module) = self.module.take() {
            unsafe { module.free_memory() };
        }
    }
}

impl WordProgram {
    #[inline]
    pub fn evaluate(&self, signals: &mut [u64]) {
        unsafe { (self.evaluate_fn)(signals.as_mut_ptr(), self.pointers.as_ptr()) }
    }

    #[inline]
    pub fn sample(&mut self, signals: &mut [u64]) {
        unsafe {
            (self.sample_fn)(
                signals.as_mut_ptr(),
                self.next.as_mut_ptr(),
                self.pointers.as_ptr(),
            )
        }
    }
}

impl JitCompiler<'_> {
    // A wider carry or product can be computed in one word only when the
    // high bits are discarded before another operation can observe them.
    fn suitable(
        &self,
        expr: &ExprDef,
        truncate: bool,
        seen: &mut HashSet<(usize, bool)>,
        budget: &mut usize,
    ) -> bool {
        if *budget == 0 {
            return false;
        }
        *budget -= 1;
        let width = Self::expr_width(expr, &self.widths, &self.name_to_idx);
        if width > 64 && !truncate {
            return false;
        }
        let mut fits = |sub, low| self.suitable(sub, low, seen, budget);
        match expr {
            ExprDef::Signal { name, .. } => self.name_to_idx.contains_key(name),
            ExprDef::Literal { .. } => true,
            ExprDef::ExprRef { id, .. } => {
                let low = width <= 64 || truncate;
                if !seen.insert((*id, low)) {
                    return true;
                }
                self.exprs
                    .get(*id)
                    .is_some_and(|sub| self.suitable(sub, low, seen, budget))
            }
            ExprDef::UnaryOp { operand, op, .. } => {
                matches!(
                    op.as_str(),
                    "~" | "not" | "&" | "reduce_and" | "|" | "reduce_or" | "^" | "reduce_xor"
                ) && fits(operand, false)
            }
            ExprDef::BinaryOp {
                left, right, op, ..
            } => {
                let low = matches!(op.as_str(), "+" | "-" | "*" | "&" | "|" | "^");
                (low || matches!(
                    op.as_str(),
                    "/" | "%" | "<<" | ">>" | "==" | "!=" | "<" | ">" | "<=" | "le" | ">="
                )) && fits(left, low)
                    && fits(right, low)
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => fits(condition, false) && fits(when_true, true) && fits(when_false, true),
            ExprDef::Slice { base, .. } => fits(base, false),
            ExprDef::Concat { parts, .. } => parts.iter().all(|part| fits(part, false)),
            ExprDef::Resize { expr, .. } => fits(expr, true),
            ExprDef::MemRead { memory, addr, .. } => {
                self.mem_name_to_idx.contains_key(memory) && fits(addr, false)
            }
        }
    }

    pub fn compile(
        mut self,
        ir: &ModuleIR,
        sequential: &[(String, ExprDef)],
        initial: &[Vec<RuntimeValue>],
    ) -> Result<Option<WordProgram>, String> {
        // Cranelift functions are monolithic. Avoid submitting very large
        // imported designs or multiword state to the scalar code generator.
        let mut budget = 65_536;
        if self.widths.iter().any(|w| *w > 64)
            || ir
                .memories
                .iter()
                .any(|mem| mem.width > 64 || mem.depth == 0)
            || !ir.assigns.iter().all(|a| {
                self.name_to_idx.contains_key(&a.target)
                    && self.suitable(&a.expr, false, &mut HashSet::new(), &mut budget)
            })
        {
            return Ok(None);
        }
        let mut seen = HashSet::new();
        if !sequential.iter().all(|(target, expr)| {
            self.name_to_idx.contains_key(target)
                && self.suitable(expr, false, &mut seen, &mut budget)
        }) {
            return Ok(None);
        }

        let evaluate_fn = self.compile_evaluate(&ir.assigns, initial.len())?;
        let sample_fn = self.compile_seq_sample(sequential, initial.len())?;
        let memories: Vec<Vec<u64>> = initial
            .iter()
            .map(|array| array.iter().map(|value| value.low_u128() as u64).collect())
            .collect();
        let pointers = memories.iter().map(|array| array.as_ptr()).collect();
        Ok(Some(WordProgram {
            module: Some(self.module),
            evaluate_fn,
            sample_fn,
            next: vec![0; sequential.len()],
            memories,
            pointers,
        }))
    }
}
