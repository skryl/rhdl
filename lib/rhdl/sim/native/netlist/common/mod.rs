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
struct Dff {
    d: usize,
    q: usize,
    rst: Option<usize>,
    en: Option<usize>,
    #[serde(default)]
    reset_value: i64,
    initial_value: Option<i64>,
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
        for d in &self.dffs {
            if [d.d, d.q]
                .into_iter()
                .chain(d.rst)
                .chain(d.en)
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
    latches: Vec<SrLatch>,
}

impl Simulator {
    fn new(json: &str, config: &str) -> Result<Self, String> {
        let ir: NetlistIR =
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
            dffs: ir.dffs,
            latches: ir.sr_latches,
        };
        sim.reset();
        Ok(sim)
    }

    fn reset(&mut self) {
        self.nets.fill(0);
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

    fn evaluate(&mut self) {
        let width = self.masks.len();
        // A latch change must also propagate through its combinational fan-out.
        // Bound feedback by the number of storage elements in the path.
        for _ in 0..=self.latches.len() {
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
            if !changed {
                break;
            }
        }
    }

    fn tick(&mut self) {
        self.evaluate();
        let words = self.masks.len();
        // Sample all D inputs before committing any Q. Reset wins over enable.
        for (idx, dff) in self.dffs.iter().enumerate() {
            for (word, &mask) in self.masks.iter().enumerate() {
                let read = |net: usize| self.nets[net * words + word];
                let mut next = read(dff.d);
                if let Some(en) = dff.en {
                    let enable = read(en);
                    next = (next & enable) | (read(dff.q) & !enable);
                }
                if let Some(rst) = dff.rst {
                    let reset = read(rst);
                    next = (next & !reset) | if dff.reset_value != 0 { reset } else { 0 };
                }
                self.next_q[idx * words + word] = next & mask;
            }
        }
        for (dff, next) in self.dffs.iter().zip(self.next_q.chunks_exact(words)) {
            let base = dff.q * words;
            self.nets[base..base + words].copy_from_slice(next);
        }
        self.evaluate();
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
