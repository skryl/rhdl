//! Scheduled gate evaluator for the common netlist simulator.
#[path = "../../common/mod.rs"]
mod common;
use common::{Evaluator, GateType, NetlistIR};

/// Internal gate representation optimized for evaluation
#[derive(Debug, Clone)]
enum Gate {
    And {
        in1: usize,
        in2: usize,
        out: usize,
    },
    Or {
        in1: usize,
        in2: usize,
        out: usize,
    },
    Xor {
        in1: usize,
        in2: usize,
        out: usize,
    },
    Not {
        input: usize,
        out: usize,
    },
    Mux {
        a: usize,
        b: usize,
        sel: usize,
        out: usize,
    },
    Buf {
        input: usize,
        out: usize,
    },
    Const {
        out: usize,
        value: u64,
    },
}

struct Backend(Vec<Gate>);

impl Evaluator for Backend {
    fn new(ir: &NetlistIR, _config: &str) -> Result<Self, String> {
        let gates: Vec<Gate> = ir
            .schedule
            .iter()
            .map(|&idx| {
                let g = &ir.gates[idx];
                match g.gate_type {
                    GateType::And => Gate::And {
                        in1: g.inputs[0],
                        in2: g.inputs[1],
                        out: g.output,
                    },
                    GateType::Or => Gate::Or {
                        in1: g.inputs[0],
                        in2: g.inputs[1],
                        out: g.output,
                    },
                    GateType::Xor => Gate::Xor {
                        in1: g.inputs[0],
                        in2: g.inputs[1],
                        out: g.output,
                    },
                    GateType::Not => Gate::Not {
                        input: g.inputs[0],
                        out: g.output,
                    },
                    GateType::Mux => Gate::Mux {
                        a: g.inputs[0],
                        b: g.inputs[1],
                        sel: g.inputs[2],
                        out: g.output,
                    },
                    GateType::Buf => Gate::Buf {
                        input: g.inputs[0],
                        out: g.output,
                    },
                    GateType::Const => Gate::Const {
                        out: g.output,
                        value: if g.value.unwrap_or(0) == 0 {
                            0
                        } else {
                            u64::MAX
                        },
                    },
                }
            })
            .collect();

        Ok(Self(gates))
    }

    fn evaluate(&self, nets: &mut [u64], lane_mask: u64) {
        for gate in &self.0 {
            match *gate {
                Gate::And { in1, in2, out } => {
                    nets[out] = nets[in1] & nets[in2];
                }
                Gate::Or { in1, in2, out } => {
                    nets[out] = nets[in1] | nets[in2];
                }
                Gate::Xor { in1, in2, out } => {
                    nets[out] = nets[in1] ^ nets[in2];
                }
                Gate::Not { input, out } => {
                    nets[out] = (!nets[input]) & lane_mask;
                }
                Gate::Mux { a, b, sel, out } => {
                    let s = nets[sel];
                    nets[out] = (nets[a] & !s) | (nets[b] & s);
                }
                Gate::Buf { input, out } => {
                    nets[out] = nets[input];
                }
                Gate::Const { out, value } => {
                    nets[out] = value & lane_mask;
                }
            }
        }
    }
}
