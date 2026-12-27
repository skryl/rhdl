//! One representation, lane layout, and synchronous state transition for each
//! evaluator of a gate netlist lowered from a verified CIRCT hierarchy.

use super::Backend;
use serde::Deserialize;
use std::collections::HashMap;

mod ffi;

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum GateType {
    And,
    Or,
    Xor,
    Not,
    Mux,
    Buf,
    Const,
}

#[derive(Deserialize)]
pub(crate) struct GateDef {
    #[serde(rename = "type")]
    pub gate_type: GateType,
    pub inputs: Vec<usize>,
    pub output: usize,
    pub value: Option<i64>,
}

#[derive(Deserialize)]
struct WritePort {
    clock: usize,
    en: usize,
    d: usize,
}

#[derive(Deserialize)]
struct Dff {
    d: usize,
    q: usize,
    rst: Option<usize>,
    en: Option<usize>,
    #[serde(default)]
    reset_value: i64,
    initial_value: Option<i64>,
    #[serde(default)]
    async_reset: bool,
    clock: Option<usize>,
    #[serde(default)]
    other_writes: Vec<WritePort>,
}

#[derive(Deserialize)]
struct SrLatch {
    s: usize,
    r: usize,
    en: usize,
    q: usize,
    qn: usize,
}

#[derive(Deserialize)]
pub(crate) struct NetlistIR {
    net_count: usize,
    pub gates: Vec<GateDef>,
    dffs: Vec<Dff>,
    #[serde(default)]
    clock_inputs: Vec<usize>,
    #[serde(default)]
    sr_latches: Vec<SrLatch>,
    inputs: HashMap<String, Vec<usize>>,
    outputs: HashMap<String, Vec<usize>>,
    pub schedule: Vec<usize>,
}

impl NetlistIR {
    // The native code generators use direct offsets and unroll the schedule.
    // Validate all indices once before handing the netlist to any evaluator.
    fn validate(&self) -> Result<(), String> {
        if self.net_count > i32::MAX as usize / 8 {
            return Err("Netlist exceeds addressable net count".into());
        }
        for (i, gate) in self.gates.iter().enumerate() {
            let arity = match gate.gate_type {
                GateType::Mux => 3,
                GateType::And | GateType::Xor | GateType::Or => 2,
                GateType::Buf | GateType::Not => 1,
                GateType::Const => 0,
            };
            if gate.inputs.len() != arity
                || gate.output >= self.net_count
                || gate.inputs.iter().any(|&input| input >= self.net_count)
            {
                return Err(format!(
                    "Invalid connections for {:?} gate {i}",
                    gate.gate_type
                ));
            }
        }
        if self.schedule.iter().any(|&i| i >= self.gates.len()) {
            return Err("Unknown gate in evaluation schedule".into());
        }
        for (name, nets) in self.inputs.iter().chain(&self.outputs) {
            if nets.iter().any(|&i| i >= self.net_count) {
                return Err(format!("Unknown net on port {name}"));
            }
        }
        if self.clock_inputs.iter().any(|&i| i >= self.net_count) {
            return Err("Unknown net on clock input".into());
        }
        for d in &self.dffs {
            if [d.d, d.q]
                .into_iter()
                .chain(d.rst)
                .chain(d.en)
                .chain(d.clock)
                .chain(d.other_writes.iter().flat_map(|p| [p.clock, p.en, p.d]))
                .any(|i| i >= self.net_count)
            {
                return Err("Unknown net on flip-flop".into());
            }
        }
        for l in &self.sr_latches {
            if [l.s, l.r, l.en, l.q, l.qn]
                .iter()
                .any(|&i| i >= self.net_count)
            {
                return Err("Unknown net on latch".into());
            }
        }
        Ok(())
    }
}

pub(crate) trait Evaluator: Sized {
    fn new(ir: &NetlistIR, config: &str) -> Result<Self, String>;
    fn evaluate(&self, nets: &mut [u64], mask: u64);
    fn words(&self) -> usize {
        1
    }
    fn mode(&self) -> &'static str {
        "scalar"
    }
    fn compile(&mut self) -> Result<(), String> {
        Ok(())
    }
    fn compiled(&self) -> bool {
        true
    }
    fn generated_code(&self) -> &str {
        ""
    }
}

struct Simulator {
    backend: Backend,
    net_count: usize,
    gate_count: usize,
    lanes: usize,
    masks: Vec<u64>,
    nets: Vec<u64>,
    inputs: HashMap<String, Vec<usize>>,
    outputs: HashMap<String, Vec<usize>>,
    dffs: Vec<Dff>,
    next_q: Vec<u64>,
    clock_inputs: Vec<usize>,
    explicit_clock: bool,
    unclocked: bool,
    clocks: Vec<usize>,
    previous: Vec<u64>,
    rising: Vec<u64>,
    async_resets: Vec<usize>,
    latches: Vec<SrLatch>,
}

impl Simulator {
    fn new(json: &str, config: &str) -> Result<Self, String> {
        let mut ir: NetlistIR =
            serde_json::from_str(json).map_err(|e| format!("Failed to parse netlist JSON: {e}"))?;
        ir.validate()?;
        let (mode, lanes) = config.split_once(':').unwrap_or((config, config));
        let backend = Backend::new(&ir, mode)?;
        let words = backend.words();
        let lanes = lanes.parse::<usize>().unwrap_or(words * 64);
        if lanes == 0 || lanes > words * 64 {
            return Err(format!(
                "Invalid lane count {lanes} for {} evaluator",
                backend.mode()
            ));
        }
        let masks = (0..words)
            .map(|word| match lanes.saturating_sub(64 * word) {
                n if n >= 64 => u64::MAX,
                n => (1u64 << n) - 1,
            })
            .collect();
        // Intern clock nets once, before the per-lane evaluation loop.
        let mut clocks = Vec::new();
        let mut clock_slots = HashMap::new();
        let mut slot = |net| {
            *clock_slots.entry(net).or_insert_with(|| {
                clocks.push(net);
                clocks.len() - 1
            })
        };
        let mut async_resets = Vec::new();
        for (idx, dff) in ir.dffs.iter_mut().enumerate() {
            dff.clock = dff.clock.map(&mut slot);
            for port in &mut dff.other_writes {
                port.clock = slot(port.clock);
            }
            if dff.async_reset && dff.rst.is_some() {
                async_resets.push(idx);
            }
        }
        let mut sim = Self {
            backend,
            lanes,
            masks,
            net_count: ir.net_count,
            gate_count: ir.gates.len(),
            nets: vec![0; ir.net_count * words],
            inputs: ir.inputs,
            outputs: ir.outputs,
            next_q: vec![0; ir.dffs.len() * words],
            clock_inputs: ir.clock_inputs,
            explicit_clock: false,
            unclocked: ir.dffs.iter().any(|dff| dff.clock.is_none()),
            previous: vec![0; clocks.len() * words],
            rising: vec![0; clocks.len() * words],
            clocks,
            async_resets,
            dffs: ir.dffs,
            latches: ir.sr_latches,
        };
        sim.reset();
        Ok(sim)
    }

    fn reset(&mut self) {
        self.nets.fill(0);
        self.explicit_clock = false;
        self.previous.fill(0);
        let width = self.masks.len();
        for dff in &self.dffs {
            if dff.initial_value.unwrap_or(dff.reset_value) != 0 {
                let base = dff.q * width;
                self.nets[base..base + width].copy_from_slice(&self.masks);
            }
        }
        for l in &self.latches {
            let base = l.qn * width;
            self.nets[base..base + width].copy_from_slice(&self.masks);
        }
    }

    fn poke(&mut self, name: &str, value: u64) -> Result<(), String> {
        let nets = self
            .inputs
            .get(name)
            .ok_or_else(|| format!("Unknown input: {name}"))?;
        self.explicit_clock |= nets.iter().any(|net| self.clock_inputs.contains(net));
        let width = self.masks.len();
        for &net in nets {
            for (word, &mask) in self.masks.iter().enumerate() {
                self.nets[net * width + word] = value & mask;
            }
        }
        Ok(())
    }

    fn poke_bus(&mut self, name: &str, values: &[u64]) -> Result<(), String> {
        let nets = self
            .inputs
            .get(name)
            .ok_or_else(|| format!("Unknown input: {name}"))?;
        self.explicit_clock |= nets.iter().any(|net| self.clock_inputs.contains(net));
        let words = self.masks.len();
        for (bit, &net) in nets.iter().enumerate() {
            self.nets[net * words..(net + 1) * words].fill(0);
            if bit < 64 {
                for (lane, &value) in values.iter().take(self.lanes).enumerate() {
                    self.nets[net * words + lane / 64] |= ((value >> bit) & 1) << (lane % 64);
                }
            }
        }
        Ok(())
    }

    fn peek_bus(&self, name: &str) -> Result<Vec<u64>, String> {
        let nets = self
            .outputs
            .get(name)
            .ok_or_else(|| format!("Unknown output: {name}"))?;
        let width = self.masks.len();
        let count = self.lanes.div_ceil(64);
        let mut values = Vec::with_capacity(count * nets.len());
        for &net in nets {
            let base = net * width;
            for (word, &mask) in self.masks.iter().take(count).enumerate() {
                values.push(self.nets[base + word] & mask);
            }
        }
        Ok(values)
    }

    fn settle(&mut self) {
        let width = self.masks.len();
        // A latch change must also propagate through its combinational fan-out.
        // Bound feedback by the number of storage elements in the path.
        for _ in 0..=self.latches.len() + self.async_resets.len() {
            self.backend.evaluate(&mut self.nets, self.masks[0]);
            let mut changed = false;
            for l in &self.latches {
                for (word, &mask) in self.masks.iter().enumerate() {
                    let read = |i: usize| self.nets[i * width + word];
                    let (s, r, en, old) = (read(l.s), read(l.r), read(l.en), read(l.q));
                    let q = ((!en & old) | (en & !r & (s | old))) & mask;
                    changed |= q != old;
                    self.nets[l.q * width + word] = q;
                    self.nets[l.qn * width + word] = !q & mask;
                }
            }
            for &idx in &self.async_resets {
                let dff = &self.dffs[idx];
                for word in 0..width {
                    let reset = self.nets[dff.rst.unwrap() * width + word];
                    if reset == 0 {
                        continue;
                    }
                    let old = &mut self.nets[dff.q * width + word];
                    let next = (*old & !reset) | if dff.reset_value != 0 { reset } else { 0 };
                    changed |= next != *old;
                    *old = next;
                }
            }
            if !changed {
                break;
            }
        }
    }

    fn capture_clocks(&mut self) {
        let words = self.masks.len();
        for (&net, last) in self
            .clocks
            .iter()
            .zip(self.previous.chunks_exact_mut(words))
        {
            last.copy_from_slice(&self.nets[net * words..(net + 1) * words]);
        }
    }

    fn evaluate(&mut self) {
        self.settle();
        self.capture_clocks();
    }

    fn tick(&mut self) {
        if self.explicit_clock || self.clock_inputs.is_empty() {
            self.step_edges(self.unclocked);
            return;
        }
        // Preserve the public implicit pulse when no clock is driven.
        let words = self.masks.len();
        for &net in &self.clock_inputs {
            self.nets[net * words..(net + 1) * words].copy_from_slice(&self.masks);
        }
        self.step_edges(self.unclocked);
        for &net in &self.clock_inputs {
            self.nets[net * words..(net + 1) * words].fill(0);
        }
        self.step_edges(false);
    }

    fn step_edges(&mut self, mut unclocked: bool) {
        let words = self.masks.len();
        self.settle();
        // Sample simultaneous edges together. A derived clock sees the
        // state committed by the preceding domain, once per lane per step.
        for _ in 0..=self.clocks.len() {
            let mut any = unclocked;
            for (slot, &net) in self.clocks.iter().enumerate() {
                for word in 0..words {
                    let value = self.nets[net * words + word];
                    let index = slot * words + word;
                    self.rising[index] = value & !self.previous[index];
                    self.previous[index] |= value;
                    any |= self.rising[index] != 0;
                }
            }
            if !any {
                break;
            }
            self.sample_dffs(unclocked);
            unclocked = false;
            for (dff, next) in self.dffs.iter().zip(self.next_q.chunks_exact(words)) {
                let base = dff.q * words;
                self.nets[base..base + words].copy_from_slice(next);
            }
            self.settle();
        }
        self.capture_clocks();
    }

    fn sample_dffs(&mut self, unclocked: bool) {
        let words = self.masks.len();
        for (idx, dff) in self.dffs.iter().enumerate() {
            for (word, &mask) in self.masks.iter().enumerate() {
                let read = |net: usize| self.nets[net * words + word];
                let rising = |slot: usize| self.rising[slot * words + word];
                let edge = dff.clock.map_or(if unclocked { mask } else { 0 }, rising);
                let enable = edge & dff.en.map_or(mask, read);
                let mut next = (read(dff.q) & !enable) | (read(dff.d) & enable);
                for port in &dff.other_writes {
                    let write = rising(port.clock) & read(port.en);
                    next = (next & !write) | (read(port.d) & write);
                }
                if let Some(rst) = dff.rst {
                    let reset = read(rst) & if dff.async_reset { mask } else { edge };
                    next = (next & !reset) | if dff.reset_value != 0 { reset } else { 0 };
                }
                self.next_q[idx * words + word] = next & mask;
            }
        }
    }

    fn run_ticks(&mut self, n: usize) {
        for _ in 0..n {
            self.tick();
        }
    }

    fn input_names_csv(&self) -> String {
        let mut names: Vec<&str> = self.inputs.keys().map(String::as_str).collect();
        names.sort_unstable();
        names.join(",")
    }

    fn output_names_csv(&self) -> String {
        let mut names: Vec<&str> = self.outputs.keys().map(String::as_str).collect();
        names.sort_unstable();
        names.join(",")
    }
}
