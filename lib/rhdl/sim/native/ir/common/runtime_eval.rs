// Evaluate wide values and operations outside the word-sized instruction set
// identically in the interpreter, JIT and native compiler fallback.
impl CoreSimulator {
    /// One byte replaces one cell. Use the same masking and high-word handling
    /// as a synchronous write and wrap at the memory's declared depth.
    pub(crate) fn write_memory_bytes(&mut self, memory_idx: usize, offset: usize, bytes: &[u8]) {
        let Some((depth, width)) = self.memory_layout(memory_idx) else {
            return;
        };
        if depth == 0 {
            return;
        }
        for (i, &byte) in bytes.iter().enumerate() {
            let addr = offset.wrapping_add(i) % depth;
            self.store_memory_runtime_value(
                memory_idx,
                width,
                addr,
                RuntimeValue::from_u128(byte as u128, width),
            );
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
            ExprDef::Signal { name, width } => self
                .name_to_idx
                .get(name)
                .map(|&idx| self.signal_runtime_value(idx, *width))
                .unwrap_or_else(|| RuntimeValue::zero(*width)),
            ExprDef::SignalIndex { idx, width } => self.signal_runtime_value(*idx, *width),
            ExprDef::Literal { parsed, .. } => parsed.as_ref().expect("prepared literal").clone(),
            ExprDef::ExprRef { id, width } => {
                let should_cache = self.expr_ref_use_counts.get(*id).copied().unwrap_or(0) > 1;
                if should_cache {
                    if let Some(value) = cache.get(*id) {
                        return value.resize(*width);
                    }
                }
                let Some(expr) = self.expression_pool().get(*id) else {
                    return RuntimeValue::zero(*width);
                };
                let value = self.eval_expr_runtime_with_cache(expr, cache);
                if should_cache {
                    cache.store(*id, value.clone());
                }
                value.resize(*width)
            }
            ExprDef::UnaryOp { op, operand, width } => {
                let src = self.eval_expr_runtime_with_cache(operand, cache);
                match op.as_str() {
                    "~" | "not" => RuntimeValue::from_signed_i128(-1, *width).bitxor(&src, *width),
                    "&" | "reduce_and" => {
                        let op_width = operand.width();
                        RuntimeValue::from_u128(
                            if src.reduce_and(op_width) { 1 } else { 0 },
                            *width,
                        )
                    }
                    "|" | "reduce_or" => {
                        RuntimeValue::from_u128(if src.is_zero() { 0 } else { 1 }, *width)
                    }
                    "^" | "reduce_xor" => RuntimeValue::from_u128(src.reduce_xor(), *width),
                    _ => src.mask(*width),
                }
            }
            ExprDef::BinaryOp {
                op,
                left,
                right,
                width,
            } => {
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
                        let shift = Self::runtime_shift_amount(&r, right.width());
                        if shift == usize::MAX {
                            RuntimeValue::zero(*width)
                        } else {
                            l.shl(shift, *width)
                        }
                    }
                    ">>" => {
                        let shift = Self::runtime_shift_amount(&r, right.width());
                        if shift == usize::MAX {
                            RuntimeValue::zero(*width)
                        } else {
                            l.shr(shift, *width)
                        }
                    }
                    "==" | "!=" | "<" | ">" | "<=" | "le" | ">=" => {
                        let ordering = l.cmp_unsigned(&r, left.width().max(right.width()));
                        let result = match op.as_str() {
                            "==" => ordering.is_eq(),
                            "!=" => !ordering.is_eq(),
                            "<" => ordering.is_lt(),
                            ">" => ordering.is_gt(),
                            "<=" | "le" => ordering.is_le(),
                            _ => ordering.is_ge(),
                        };
                        RuntimeValue::from_u128(result as u128, *width)
                    }
                    _ => l.mask(*width),
                }
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                width,
            } => {
                let cond = self.eval_expr_runtime_with_cache(condition, cache);
                let selected = if cond.is_zero() {
                    self.eval_expr_runtime_with_cache(when_false, cache)
                } else {
                    self.eval_expr_runtime_with_cache(when_true, cache)
                };
                selected.mask(*width)
            }
            ExprDef::Slice {
                base, low, width, ..
            } => {
                let base_val = self.eval_expr_runtime_with_cache(base, cache);
                base_val.slice(*low, *width)
            }
            ExprDef::Concat { parts, width } => RuntimeValue::concat(
                parts.iter().map(|part| {
                    let part_width = part.width();
                    let value = self.eval_expr_runtime_with_cache(part, cache);
                    (value, part_width)
                }),
                *width,
            ),
            ExprDef::Resize { expr, width } => self
                .eval_expr_runtime_with_cache(expr, cache)
                .resize(*width),
            ExprDef::MemRead {
                memory,
                addr,
                width,
            } => {
                let Some(&memory_idx) = self.memory_name_to_idx.get(memory) else {
                    return RuntimeValue::zero(*width);
                };
                let Some((depth, word_width)) = self.memory_layout(memory_idx) else {
                    return RuntimeValue::zero(*width);
                };
                if depth == 0 {
                    return RuntimeValue::zero(*width);
                }
                let addr_val =
                    self.eval_expr_runtime_with_cache(addr, cache).low_u128() as usize % depth;
                self.memory_runtime_value(memory_idx, word_width, addr_val)
                    .resize(*width)
            }
        }
    }
}
