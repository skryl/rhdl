//! Common executable representation for native and WebAssembly backends.
//! Operands retain expression sharing and arbitrary-width literal text.
use crate::runtime_value::RuntimeValue;
use crate::signal_value::{deserialize_integer_text, SignalValue};
use serde::Deserialize;
#[path = "runtime_plan.rs"]
mod plan;
use std::collections::{BTreeMap, HashMap, HashSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    In,
    Out,
}

#[derive(Debug, Clone, Deserialize)]
pub struct PortDef {
    pub name: String,
    pub direction: Direction,
    pub width: usize,
}

#[derive(Debug, Clone, Deserialize)]
pub struct NetDef {
    pub name: String,
    pub width: usize,
}

#[derive(Debug, Clone, Deserialize)]
pub struct RegDef {
    pub name: String,
    pub width: usize,
    #[serde(default, deserialize_with = "deserialize_integer_text")]
    pub reset_value: String,
}

impl RegDef {
    pub fn startup_value(&self) -> RuntimeValue {
        RuntimeValue::from_signed_text(&self.reset_value, self.width)
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ExprDef {
    Signal {
        name: String,
        width: usize,
    },
    #[serde(skip)]
    SignalIndex {
        idx: usize,
        width: usize,
    },
    Literal {
        #[serde(deserialize_with = "deserialize_integer_text")]
        value: String,
        width: usize,
        #[serde(skip, default)]
        parsed: Option<RuntimeValue>,
    },
    ExprRef {
        id: usize,
        width: usize,
    },
    #[serde(alias = "unary")]
    UnaryOp {
        op: String,
        operand: Box<ExprDef>,
        width: usize,
    },
    #[serde(alias = "binary")]
    BinaryOp {
        op: String,
        left: Box<ExprDef>,
        right: Box<ExprDef>,
        width: usize,
    },
    Mux {
        condition: Box<ExprDef>,
        when_true: Box<ExprDef>,
        when_false: Box<ExprDef>,
        width: usize,
    },
    Slice {
        base: Box<ExprDef>,
        #[serde(alias = "range_begin")]
        low: usize,
        #[allow(dead_code)]
        #[serde(alias = "range_end")]
        high: usize,
        width: usize,
    },
    Concat {
        parts: Vec<ExprDef>,
        width: usize,
    },
    Resize {
        expr: Box<ExprDef>,
        width: usize,
    },
    #[serde(alias = "memory_read")]
    MemRead {
        memory: String,
        addr: Box<ExprDef>,
        width: usize,
    },
}

#[derive(Debug, Clone, Deserialize)]
pub struct AssignDef {
    pub target: String,
    pub expr: ExprDef,
}

#[derive(Debug, Clone, Deserialize)]
pub struct SeqAssignDef {
    pub target: String,
    pub expr: ExprDef,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ProcessDef {
    #[allow(dead_code)]
    pub name: String,
    pub clock: Option<String>,
    pub clocked: bool,
    #[serde(default)]
    async_reset: Option<AsyncResetDef>,
    pub statements: Vec<SeqAssignDef>,
}

#[derive(Debug, Clone, Deserialize)]
struct AsyncResetDef {
    signal: String,
    #[serde(default)]
    active_low: bool,
    values: BTreeMap<String, IntegerText>,
}

/// Resolve a shared control once, even when it drives many registers.
pub(crate) struct AsyncReset {
    pub signal: usize,
    pub active_low: bool,
    pub targets: Vec<(usize, RuntimeValue)>,
    pub asserted: bool,
}

#[derive(Debug, Clone, Deserialize)]
struct IntegerText(#[serde(deserialize_with = "deserialize_integer_text")] String);

#[derive(Deserialize)]
struct MemoryInput {
    name: String,
    depth: usize,
    width: usize,
    #[serde(default)]
    initial_data: Vec<IntegerText>,
}

// Decode each word at its declared width. The split storage in two of the
// engines is an execution detail and must not narrow the reset image.
#[derive(Debug, Clone, Deserialize)]
#[serde(from = "MemoryInput")]
pub struct MemoryDef {
    pub name: String,
    pub depth: usize,
    pub width: usize,
    pub initial_data: Vec<RuntimeValue>,
}

impl From<MemoryInput> for MemoryDef {
    fn from(input: MemoryInput) -> Self {
        let initial_data = input
            .initial_data
            .into_iter()
            .take(input.depth)
            .map(|word| RuntimeValue::from_signed_text(&word.0, input.width))
            .collect();
        Self {
            name: input.name,
            depth: input.depth,
            width: input.width,
            initial_data,
        }
    }
}

impl MemoryDef {
    /// Restore a memory whose low words share a pre-cleared signal buffer.
    pub fn restore_image(&self, low: &mut [SignalValue], high: &mut Vec<Vec<u64>>) {
        if self.width > 128 {
            let limbs = self.width.div_ceil(64) - 2;
            high.resize_with(self.depth, || vec![0; limbs]);
            for words in &mut high[self.initial_data.len()..] {
                words.fill(0);
            }
        }
        for (address, value) in self.initial_data.iter().enumerate() {
            low[address] = value.low_u128();
            if self.width > 128 {
                for (i, word) in high[address].iter_mut().enumerate() {
                    *word = value.word(self.width, i + 2);
                }
            }
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct WritePortDef {
    pub memory: String,
    pub clock: String,
    pub addr: ExprDef,
    pub data: ExprDef,
    pub enable: ExprDef,
}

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
pub(crate) struct RuntimeExprEvalCache {
    epoch: u32,
    marks: Vec<u32>,
    values: Vec<RuntimeValue>,
}

impl RuntimeExprEvalCache {
    pub(crate) fn new(expr_count: usize) -> Self {
        Self {
            epoch: 1,
            marks: vec![0; expr_count],
            values: vec![RuntimeValue::Narrow(0); expr_count],
        }
    }

    pub(crate) fn next_epoch(&mut self) {
        self.epoch = self.epoch.wrapping_add(1);
        if self.epoch == 0 {
            self.marks.fill(0);
            self.epoch = 1;
        }
    }

    pub(crate) fn get(&self, id: usize) -> Option<RuntimeValue> {
        if self.marks.get(id).copied() == Some(self.epoch) {
            self.values.get(id).cloned()
        } else {
            None
        }
    }

    pub(crate) fn store(&mut self, id: usize, value: RuntimeValue) {
        if let Some(mark) = self.marks.get_mut(id) {
            *mark = self.epoch;
        }
        if let Some(slot) = self.values.get_mut(id) {
            *slot = value;
        }
    }
}

// Resolve all references before selecting an execution engine. A missing
// signal must never become signal zero or an operation become a pass-through.
struct Symbols<'a> {
    signals: HashSet<&'a str>,
    memories: HashSet<&'a str>,
}

impl Symbols<'_> {
    fn signal(&self, name: &str) -> Result<(), String> {
        if self.signals.contains(name) {
            Ok(())
        } else {
            Err(format!("Unknown signal {name}"))
        }
    }

    fn memory(&self, name: &str) -> Result<(), String> {
        if self.memories.contains(name) {
            Ok(())
        } else {
            Err(format!("Unknown memory {name}"))
        }
    }

    fn prepare_expr(&self, expr: &mut ExprDef) -> Result<(), String> {
        match expr {
            ExprDef::Signal { name, .. } => self.signal(name)?,
            ExprDef::Literal {
                value,
                width,
                parsed,
            } => {
                *parsed = Some(RuntimeValue::from_signed_text(value, *width));
            }
            ExprDef::UnaryOp { op, operand, .. } => {
                if !matches!(
                    op.as_str(),
                    "~" | "not" | "&" | "reduce_and" | "|" | "reduce_or" | "^" | "reduce_xor"
                ) {
                    return Err(format!("Unsupported unary operator {op}"));
                }
                self.prepare_expr(operand)?;
            }
            ExprDef::BinaryOp {
                op, left, right, ..
            } => {
                if !matches!(
                    op.as_str(),
                    "+" | "-"
                        | "*"
                        | "/"
                        | "%"
                        | "&"
                        | "|"
                        | "^"
                        | "<<"
                        | ">>"
                        | "=="
                        | "!="
                        | "<"
                        | ">"
                        | "<="
                        | "le"
                        | ">="
                ) {
                    return Err(format!("Unsupported binary operator {op}"));
                }
                self.prepare_expr(left)?;
                self.prepare_expr(right)?;
            }
            ExprDef::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => {
                self.prepare_expr(condition)?;
                self.prepare_expr(when_true)?;
                self.prepare_expr(when_false)?;
            }
            ExprDef::Slice { base, .. } => self.prepare_expr(base)?,
            ExprDef::Concat { parts, .. } => {
                for part in parts {
                    self.prepare_expr(part)?;
                }
            }
            ExprDef::Resize { expr, .. } => self.prepare_expr(expr)?,
            ExprDef::MemRead { memory, addr, .. } => {
                self.memory(memory)?;
                self.prepare_expr(addr)?;
            }
            ExprDef::SignalIndex { .. } | ExprDef::ExprRef { .. } => {}
        }
        Ok(())
    }
}

impl ModuleIR {
    pub(crate) fn async_resets(
        &self,
        indices: &HashMap<String, usize>,
        widths: &[usize],
    ) -> Result<Vec<AsyncReset>, String> {
        let mut groups = BTreeMap::new();
        for process in &self.processes {
            let Some(reset) = &process.async_reset else { continue };
            let &signal = indices.get(&reset.signal)
                .ok_or_else(|| format!("Unknown asynchronous reset signal {}", reset.signal))?;
            if !process.clocked || widths[signal] != 1 {
                return Err(format!("Invalid asynchronous reset on {}", process.name));
            }
            let group = groups.entry((signal, reset.active_low)).or_insert_with(|| AsyncReset {
                signal,
                active_low: reset.active_low,
                targets: Vec::new(),
                asserted: false,
            });
            for (name, value) in &reset.values {
                if !process.statements.iter().any(|stmt| stmt.target == *name) {
                    return Err(format!("Unknown asynchronous reset target {name} in {}", process.name));
                }
                let target = indices[name];
                let word = RuntimeValue::from_signed_text(&value.0, widths[target]);
                group.targets.push((target, word));
            }
        }
        Ok(groups.into_values().collect())
    }

    pub(super) fn prepare(&mut self) -> Result<(), String> {
        let symbols = Symbols {
            signals: self
                .ports
                .iter()
                .map(|port| port.name.as_str())
                .chain(self.nets.iter().map(|net| net.name.as_str()))
                .chain(self.regs.iter().map(|reg| reg.name.as_str()))
                .collect(),
            memories: self.memories.iter().map(|mem| mem.name.as_str()).collect(),
        };
        for expr in &mut self.exprs {
            symbols.prepare_expr(expr)?;
        }
        for assign in &mut self.assigns {
            symbols.signal(&assign.target)?;
            symbols.prepare_expr(&mut assign.expr)?;
        }
        for process in &mut self.processes {
            if process.clocked {
                if let Some(clock) = &process.clock {
                    symbols.signal(clock)?;
                }
            }
            for stmt in &mut process.statements {
                symbols.signal(&stmt.target)?;
                symbols.prepare_expr(&mut stmt.expr)?;
            }
        }
        for port in &mut self.write_ports {
            symbols.memory(&port.memory)?;
            symbols.signal(&port.clock)?;
            symbols.prepare_expr(&mut port.addr)?;
            symbols.prepare_expr(&mut port.data)?;
            symbols.prepare_expr(&mut port.enable)?;
        }
        self.schedule_assignments();
        Ok(())
    }

    pub(crate) fn expr_ref_use_counts(&self) -> Vec<usize> {
        let mut counts = vec![0usize; self.exprs.len()];

        for expr in &self.exprs {
            Self::accumulate_direct_expr_ref_uses(expr, &mut counts);
        }
        for assign in &self.assigns {
            Self::accumulate_direct_expr_ref_uses(&assign.expr, &mut counts);
        }
        for process in &self.processes {
            for stmt in &process.statements {
                Self::accumulate_direct_expr_ref_uses(&stmt.expr, &mut counts);
            }
        }
        for port in &self.write_ports {
            Self::accumulate_direct_expr_ref_uses(&port.addr, &mut counts);
            Self::accumulate_direct_expr_ref_uses(&port.data, &mut counts);
            Self::accumulate_direct_expr_ref_uses(&port.enable, &mut counts);
        }

        counts
    }

    fn accumulate_direct_expr_ref_uses(expr: &ExprDef, counts: &mut [usize]) {
        match expr {
            ExprDef::Signal { .. } | ExprDef::SignalIndex { .. } | ExprDef::Literal { .. } => {}
            ExprDef::ExprRef { id, .. } => {
                if let Some(count) = counts.get_mut(*id) {
                    *count += 1;
                }
            }
            ExprDef::UnaryOp { operand, .. } => {
                Self::accumulate_direct_expr_ref_uses(operand, counts)
            }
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

    // Stable topological order over every driver of each referenced signal.
    fn visit_signals<'a>(
        &'a self,
        root: &'a ExprDef,
        seen: &mut HashSet<usize>,
        work: &mut Vec<&'a ExprDef>,
        mut visit: impl FnMut(&str),
    ) {
        seen.clear();
        work.push(root);
        while let Some(expr) = work.pop() {
            match expr {
                ExprDef::Signal { name, .. } => {
                    visit(name);
                }
                ExprDef::ExprRef { id, .. } => {
                    if seen.insert(*id) {
                        work.push(&self.exprs[*id]);
                    }
                }
                ExprDef::UnaryOp { operand, .. } => work.push(operand),
                ExprDef::BinaryOp { left, right, .. } => {
                    work.push(left);
                    work.push(right);
                }
                ExprDef::Mux {
                    condition,
                    when_true,
                    when_false,
                    ..
                } => {
                    work.push(condition);
                    work.push(when_true);
                    work.push(when_false);
                }
                ExprDef::Slice { base, .. } => work.push(base),
                ExprDef::Concat { parts, .. } => work.extend(parts),
                ExprDef::Resize { expr, .. } => work.push(expr),
                ExprDef::MemRead { addr, .. } => work.push(addr),
                ExprDef::Literal { .. } | ExprDef::SignalIndex { .. } => {}
            }
        }
    }

    /// A batched pulse can sample settled data directly only if the clock
    /// drives every domain and has no other combinational fanout. Include all
    /// copies so a sequential RHS reading the clock sees its high level.
    pub(crate) fn direct_clock_tree(
        &self,
        root: &str,
        indices: &HashMap<String, usize>,
        clocks: &[usize],
    ) -> Vec<usize> {
        let Some(&input) = indices.get(root) else {
            return Vec::new();
        };
        if clocks.is_empty()
            || !self
                .ports
                .iter()
                .any(|port| port.name == root && port.width == 1 && port.direction == Direction::In)
        {
            return Vec::new();
        }
        let mut tree = vec![input];
        let mut names = HashSet::from([root]);
        // Assignments are in topological order. Only unmodified one-bit
        // copies are safe, never gates, inversions or feedback.
        for assign in &self.assigns {
            if let ExprDef::Signal { name, width: 1 } = &assign.expr {
                if names.contains(name.as_str()) {
                    let Some(&target) = indices.get(&assign.target) else {
                        return Vec::new();
                    };
                    if !names.insert(&assign.target) {
                        return Vec::new();
                    }
                    tree.push(target);
                }
            }
        }
        if !clocks.iter().all(|index| tree.contains(index)) {
            return Vec::new();
        }
        let mut seen = HashSet::new();
        let mut work = Vec::new();
        for assign in &self.assigns {
            if names.contains(assign.target.as_str()) {
                if matches!(&assign.expr, ExprDef::Signal { name, width: 1 } if names.contains(name.as_str()))
                {
                    continue;
                }
                return Vec::new();
            }
            let mut uses_clock = false;
            self.visit_signals(&assign.expr, &mut seen, &mut work, |name| {
                uses_clock |= names.contains(name)
            });
            if uses_clock {
                return Vec::new();
            }
        }
        tree
    }

    // Registers, including synchronous reads, break combinational paths. Keep
    // the declaration order for unresolved feedback (for example SR latches).
    fn assignment_order(&self) -> (Vec<usize>, Vec<usize>) {
        let mut writers: HashMap<&str, Vec<usize>> = HashMap::new();
        for (i, assign) in self.assigns.iter().enumerate() {
            writers.entry(&assign.target).or_default().push(i);
        }
        let len = self.assigns.len();
        let mut readers = vec![Vec::new(); len];
        let mut pending = vec![0usize; len];
        let mut ready = Vec::new();
        let mut seen = HashSet::new();
        let mut deps = HashSet::new();
        let mut work = Vec::new();
        for (i, assign) in self.assigns.iter().enumerate() {
            deps.clear();
            self.visit_signals(&assign.expr, &mut seen, &mut work, |name| {
                if let Some(indices) = writers.get(name) {
                    deps.extend(indices.iter().copied());
                }
            });
            pending[i] = deps.len();
            if deps.is_empty() {
                ready.push(i);
            }
            for &dep in &deps {
                readers[dep].push(i);
            }
        }
        let mut next = Vec::new();
        let mut ordered = Vec::with_capacity(len);
        while !ready.is_empty() {
            for i in ready.drain(..) {
                ordered.push(i);
                for &reader in &readers[i] {
                    pending[reader] -= 1;
                    if pending[reader] == 0 {
                        next.push(reader);
                    }
                }
            }
            next.sort_unstable();
            std::mem::swap(&mut ready, &mut next);
        }
        (ordered, pending)
    }

    // A pair of buses may carry disjoint bits in opposite directions.
    // Follow only copies, concatenations and slices through single-driver
    // wires. Stop at real logic, mismatched widths or actual feedback.
    fn forward_packed_slices(&mut self, pending: &[usize]) -> bool {
        let mut drivers = HashMap::new();
        for (i, assign) in self.assigns.iter().enumerate() {
            drivers
                .entry(assign.target.as_str())
                .and_modify(|v| *v = None)
                .or_insert((pending[i] != 0).then_some(&assign.expr));
        }
        drivers.retain(|_, driver| driver.is_some());

        let project = |base: &ExprDef, low: usize, width: usize| -> Option<ExprDef> {
            let mut work = vec![(base, low, width)];
            let mut result = Vec::new();
            let mut seen = HashSet::new();
            let mut packed = false;
            let mut emitted = 0;
            while let Some((expr, low, bits)) = work.pop() {
                let end = low.checked_add(bits)?;
                if bits == 0 || end > expr.width() {
                    return None;
                }
                match expr {
                    ExprDef::Signal { name, .. } if drivers.contains_key(name.as_str()) => {
                        let driver = drivers[name.as_str()]?;
                        // Each destination interval may independently repeat a source.
                        if driver.width() != expr.width()
                            || !seen.insert((name.as_str(), low, bits, emitted))
                        {
                            return None;
                        }
                        work.push((driver, low, bits));
                    }
                    ExprDef::ExprRef { id, .. } => work.push((&self.exprs[*id], low, bits)),
                    ExprDef::Slice {
                        base, low: offset, ..
                    } => work.push((base, low.checked_add(*offset)?, bits)),
                    ExprDef::Concat { parts, .. } => {
                        // Push intersections from low to high so the stack
                        // emits the most significant fragment first.
                        packed = true;
                        let mut offset = 0usize;
                        for part in parts.iter().rev() {
                            let next = offset.checked_add(part.width())?;
                            let start = low.max(offset);
                            let stop = end.min(next);
                            if start < stop {
                                work.push((part, start - offset, stop - start));
                            }
                            if next >= end {
                                break;
                            }
                            offset = next;
                        }
                    }
                    ExprDef::Signal { .. } | ExprDef::Literal { .. } => {
                        emitted += bits;
                        result.push(if expr.width() == bits {
                            expr.clone()
                        } else {
                            ExprDef::Slice {
                                base: Box::new(expr.clone()),
                                low,
                                high: end - 1,
                                width: bits,
                            }
                        });
                    }
                    _ => return None,
                }
            }
            if !packed || emitted != width {
                return None;
            }
            if result.len() == 1 {
                result.pop()
            } else {
                Some(ExprDef::Concat {
                    parts: result,
                    width,
                })
            }
        };

        // Collect changes first so rewrites never depend on statement order.
        let rewrite = |(i, expr): (usize, &ExprDef)| {
            if matches!(
                expr,
                ExprDef::Signal { .. } | ExprDef::ExprRef { .. } | ExprDef::Literal { .. }
            ) {
                return None;
            }
            let mut new = expr.clone();
            new.rewrite_slices(&project).then_some((i, new))
        };
        let pool: Vec<_> = self.exprs.iter().enumerate().filter_map(rewrite).collect();
        let assigns: Vec<_> = self
            .assigns
            .iter()
            .map(|a| &a.expr)
            .enumerate()
            .filter(|(i, _)| pending[*i] != 0)
            .filter_map(rewrite)
            .collect();
        if pool.is_empty() && assigns.is_empty() {
            return false;
        }
        for (i, expr) in pool {
            self.exprs[i] = expr;
        }
        for (i, expr) in assigns {
            self.assigns[i].expr = expr;
        }
        true
    }

    fn schedule_assignments(&mut self) {
        let (mut ordered, mut pending) = self.assignment_order();
        if ordered.len() < self.assigns.len() && self.forward_packed_slices(&pending) {
            (ordered, pending) = self.assignment_order();
        }
        ordered.extend((0..self.assigns.len()).filter(|&i| pending[i] != 0));
        if !ordered.iter().copied().eq(0..self.assigns.len()) {
            let mut entries: Vec<_> = self.assigns.drain(..).map(Some).collect();
            self.assigns
                .extend(ordered.into_iter().map(|i| entries[i].take().unwrap()));
        }
    }
}

impl ExprDef {
    // Compiled artifacts can contain both inline and shared expressions.
    // Walk each pool entry separately, never expanding expression references.
    fn rewrite_slices(
        &mut self,
        project: &impl Fn(&ExprDef, usize, usize) -> Option<ExprDef>,
    ) -> bool {
        match self {
            Self::Slice {
                base, low, width, ..
            } => {
                if let Some(replacement) = project(base, *low, *width) {
                    *self = replacement;
                    return true;
                }
                base.rewrite_slices(project)
            }
            Self::UnaryOp { operand, .. } => operand.rewrite_slices(project),
            Self::BinaryOp { left, right, .. } => {
                left.rewrite_slices(project) | right.rewrite_slices(project)
            }
            Self::Mux {
                condition,
                when_true,
                when_false,
                ..
            } => {
                condition.rewrite_slices(project)
                    | when_true.rewrite_slices(project)
                    | when_false.rewrite_slices(project)
            }
            Self::Concat { parts, .. } => parts.iter_mut().fold(false, |changed, part| {
                changed | part.rewrite_slices(project)
            }),
            Self::Resize { expr, .. } => expr.rewrite_slices(project),
            Self::MemRead { addr, .. } => addr.rewrite_slices(project),
            _ => false,
        }
    }

    pub fn width(&self) -> usize {
        match self {
            Self::Signal { width, .. }
            | Self::SignalIndex { width, .. }
            | Self::Literal { width, .. }
            | Self::ExprRef { width, .. }
            | Self::UnaryOp { width, .. }
            | Self::BinaryOp { width, .. }
            | Self::Mux { width, .. }
            | Self::Slice { width, .. }
            | Self::Concat { width, .. }
            | Self::Resize { width, .. }
            | Self::MemRead { width, .. } => *width,
        }
    }
}

pub struct WordSchedule {
    pub barriers: Vec<bool>,
    pub wide_constants: Vec<(usize, RuntimeValue)>,
}

impl ModuleIR {
    // Scalar bytecode and Cranelift can reuse a shared expression until
    // a store changes a previously read signal. Budget the DAG as emitted.
    pub fn word_schedule(
        &self,
        names: &HashMap<String, usize>,
        widths: &[usize],
        memories: &HashMap<String, usize>,
        mut budget: usize,
    ) -> Option<WordSchedule> {
        if self.ports.iter().any(|p| p.width > 64)
            || self.regs.iter().any(|r| r.width > 64)
            || self.memories.iter().any(|m| m.width > 64 || m.depth == 0)
        {
            return None;
        }
        // Preserve tied-off internal probes at their declared width. Only
        // singly driven literals outside the scalar data path qualify.
        let mut wide_nets: HashSet<_> = self.nets.iter()
            .filter(|n| n.width > 64)
            .map(|n| n.name.as_str())
            .collect();
        let mut wide_constants = Vec::new();
        let analysis = WordAnalysis {
            exprs: &self.exprs,
            widths,
            name_to_idx: names,
            mem_name_to_idx: memories,
        };
        let mut seen = HashSet::new();
        let mut reads = HashSet::new();
        let mut barriers = Vec::new();
        for a in &self.assigns {
            let target = names.get(&a.target)?;
            if widths[*target] > 64 {
                if !wide_nets.remove(a.target.as_str()) {
                    return None;
                }
                let literal = match &a.expr {
                    ExprDef::ExprRef { id, .. } => self.exprs.get(*id)?,
                    other => other,
                };
                let ExprDef::Literal { parsed: Some(value), .. } = literal else {
                    return None;
                };
                wide_constants.push((*target, value.resize(a.expr.width()).resize(widths[*target])));
                barriers.push(false);
                continue;
            }
            if !analysis.suitable(&a.expr, false, &mut seen, &mut budget, &mut reads) {
                return None;
            }
            let invalidate = reads.contains(target);
            barriers.push(invalidate);
            if invalidate {
                seen.clear();
                reads.clear();
            }
        }

        if !wide_nets.is_empty() {
            return None;
        }

        // Sampling writes only to a separate next-state buffer.
        seen.clear();
        for a in self.processes.iter().flat_map(|p| &p.statements) {
            if widths[*names.get(&a.target)?] > 64
                || !analysis.suitable(&a.expr, false, &mut seen, &mut budget, &mut reads)
            {
                return None;
            }
        }
        Some(WordSchedule { barriers, wide_constants })
    }
}

struct WordAnalysis<'a> {
    widths: &'a [usize],
    exprs: &'a [ExprDef],
    name_to_idx: &'a HashMap<String, usize>,
    mem_name_to_idx: &'a HashMap<String, usize>,
}

impl WordAnalysis<'_> {
    // A wider carry or product can be computed in one word only when the
    // high bits are discarded before another operation can observe them.
    fn suitable(
        &self,
        expr: &ExprDef,
        truncate: bool,
        seen: &mut HashSet<(usize, bool)>,
        budget: &mut usize,
        reads: &mut HashSet<usize>,
    ) -> bool {
        if *budget == 0 {
            return false;
        }
        *budget -= 1;
        let width = expr.width();
        if width > 64 && !truncate {
            return false;
        }
        let mut fits = |sub, low| self.suitable(sub, low, seen, budget, reads);
        match expr {
            ExprDef::Signal { name, .. } => self.name_to_idx.get(name).is_some_and(|idx| {
                reads.insert(*idx);
                self.widths[*idx] <= 64
            }),
            ExprDef::Literal { .. } => true,
            ExprDef::SignalIndex { .. } => false,
            ExprDef::ExprRef { id, .. } => {
                let low = width <= 64 || truncate;
                if !seen.insert((*id, low)) {
                    return true;
                }
                self.exprs
                    .get(*id)
                    .is_some_and(|sub| self.suitable(sub, low, seen, budget, reads))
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
}

#[cfg(test)]
mod clock_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_unconditional_clock_copies_allow_settled_pulses() {
        let mut ir: ModuleIR = serde_json::from_value(json!({
            "name": "tree", "ports": [{"name": "clk", "direction": "in", "width": 1}],
            "nets": [], "regs": [], "processes": [],
            "assigns": [{"target":"alias", "expr":{"kind":"signal","name":"clk","width":1}}],
            "exprs": [{"kind":"signal","name":"alias","width":1}]
        }))
        .unwrap();
        let indices = HashMap::from([("clk".to_string(), 1), ("alias".to_string(), 2)]);
        assert_eq!(ir.direct_clock_tree("clk", &indices, &[1, 2]), vec![1, 2]);
        assert!(ir.direct_clock_tree("clk", &indices, &[2, 3]).is_empty());

        ir.assigns.push(AssignDef {
            target: "gated".into(),
            expr: ExprDef::UnaryOp {
                op: "~".into(),
                width: 1,
                operand: Box::new(ExprDef::ExprRef { id: 0, width: 1 }),
            },
        });
        assert!(ir.direct_clock_tree("clk", &indices, &[1, 2]).is_empty());
    }
}
