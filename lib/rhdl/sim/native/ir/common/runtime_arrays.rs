//! Recognize the array register + guarded insert chains emitted for small
//! single-clock memories. Reads may occur before the register definition.
use super::{
    code_for, comb_operands, memory_addr_width, normalize_value_name, operand_expr,
    parse_hw_array_type, parse_memory_access_target, resolve_clock_name, split_top_level,
    FrontendMemory, FrontendModule, FrontendWritePort,
};
use std::collections::HashMap;

#[derive(Default)]
pub(super) struct ArrayRegisters {
    inserts: HashMap<String, (String, String, String)>,
    guards: HashMap<String, (String, String, String)>,
}

impl ArrayRegisters {
    pub fn declare(lines: &[&str], module: &mut FrontendModule) -> Result<Self, String> {
        for line in lines
            .iter()
            .filter(|line| line.contains("!hw.array<") && line.contains("seq.firreg "))
        {
            let line = code_for(line);
            let Some((lhs, rhs)) = line.split_once('=') else {
                continue;
            };
            if !rhs.trim().starts_with("seq.firreg ") {
                continue;
            }
            let (_, ty) = rhs.split_once(':').ok_or("Missing array register type")?;
            let (depth, width) = parse_hw_array_type(ty)?;
            module.memories.push(FrontendMemory {
                name: normalize_value_name(lhs),
                depth,
                width,
                read_latency: 0,
                initial_data: Vec::new(),
            });
        }
        Ok(Self::default())
    }

    pub fn parse_update(
        &mut self,
        lhs: &str,
        rhs: &str,
        module: &mut FrontendModule,
        widths: &HashMap<String, usize>,
        clocks: &HashMap<String, String>,
    ) -> Result<bool, String> {
        let (op, ty) = rhs.split_once(':').ok_or("Missing array type")?;
        if let Some(args) = op.strip_prefix("hw.array_inject ") {
            let (target, data) = args.split_once(',').ok_or("Missing array insert data")?;
            let (base, addr) = parse_memory_access_target(target.trim())?;
            self.inserts
                .insert(lhs.into(), (base, addr, data.trim().into()));
        } else if let Some(args) = op.strip_prefix("comb.mux ") {
            let args = split_top_level(comb_operands(args), ',');
            let [enable, yes, no] = args.as_slice() else {
                return Err("Invalid array mux".into());
            };
            self.guards.insert(
                lhs.into(),
                (
                    enable.trim().into(),
                    normalize_value_name(yes),
                    normalize_value_name(no),
                ),
            );
        } else if let Some(args) = op.strip_prefix("seq.firreg ") {
            let (input, clock) = args.split_once(" clock ").ok_or("Missing array clock")?;
            if clock.split_whitespace().count() != 1 {
                return Err(format!("Unsupported array register control: {clock}"));
            }
            let clock = resolve_clock_name(&normalize_value_name(clock), clocks);
            let (depth, width) = parse_hw_array_type(ty)?;
            let mut next = normalize_value_name(input);
            let start = module.write_ports.len();
            while next != lhs {
                let (enable, yes, no) = self.guards.remove(&next).ok_or_else(|| {
                    format!("Unsupported update for array register {lhs}: {next}")
                })?;
                let (base, addr, data) = self
                    .inserts
                    .remove(&yes)
                    .ok_or_else(|| format!("Unknown guarded insert {yes}"))?;
                if base != no {
                    return Err(format!("Array mux {next} has inconsistent bases"));
                }
                module.write_ports.push(FrontendWritePort {
                    memory: lhs.into(),
                    clock: clock.clone(),
                    addr: operand_expr(&addr, widths, Some(memory_addr_width(depth)), clocks)?,
                    data: operand_expr(&data, widths, Some(width), clocks)?,
                    enable: operand_expr(&enable, widths, Some(1), clocks)?,
                });
                next = no;
            }
            // Traverse from the register input, then restore last-write priority.
            module.write_ports[start..].reverse();
        } else {
            return Ok(false);
        }
        Ok(true)
    }

    pub fn finish(self) -> Result<(), String> {
        if !self.inserts.is_empty() || !self.guards.is_empty() {
            return Err("Unsupported array update outside a clocked memory".into());
        }
        Ok(())
    }
}
