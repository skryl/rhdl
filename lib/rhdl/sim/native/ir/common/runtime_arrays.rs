//! Recognize the array register + guarded insert chains emitted for small
//! single-clock memories. Reads may occur before the register definition.
use super::{
    binary_expr, code_for, comb_operands, literal_expr, memory_addr_width, memory_read_expr,
    normalize_value_name, operand_expr, parse_hw_array_type, parse_memory_access_target,
    resolve_clock_name, split_top_level, unary_expr, FrontendMemory, FrontendModule,
    FrontendWritePort,
};
use crate::runtime_value::RuntimeValue;
use serde_json::Value;
use std::collections::HashMap;

/// A firreg preset and a constant bitcast both store word zero in the low
/// bits. Keep empty images sparse and avoid a giant integer for hex images.
pub(super) fn unpack_image(text: &str, depth: usize, width: usize) -> Result<Vec<Value>, String> {
    if text == "0" || text == "false" {
        return Ok(Vec::new());
    }
    let bits = depth.checked_mul(width).ok_or("Invalid memory size")?;
    if width == 0 || width > 128 || depth == 0 {
        return Err(format!("Unsupported memory image type: {depth} x {width}"));
    }
    if let Some(hex) = text.strip_prefix("0x") {
        if hex.is_empty() || !hex.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return Err(format!("Invalid hexadecimal memory image: {text}"));
        }
        let mut packed = hex.chars().rev().flat_map(|ch| {
            let digit = ch.to_digit(16).unwrap();
            (0..4).map(move |i| (digit >> i) & 1)
        });
        let mut image = Vec::new();
        for _ in 0..depth {
            let mut word = 0u128;
            for i in 0..width {
                if let Some(bit) = packed.next() {
                    word |= (bit as u128) << i;
                } else {
                    image.push(Value::String(word.to_string()));
                    return Ok(image);
                }
            }
            image.push(Value::String(word.to_string()));
        }
        return Ok(image);
    }

    let digits = text.strip_prefix('-').unwrap_or(text);
    if digits.is_empty() || !digits.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err(format!("Invalid memory image: {text}"));
    }
    let packed = RuntimeValue::from_signed_text(text, bits);
    Ok((0..depth)
        .map(|i| Value::String(packed.slice(i * width, width).low_u128().to_string()))
        .collect())
}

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
            let (op, ty) = rhs.split_once(':').ok_or("Missing array register type")?;
            let (depth, width) = parse_hw_array_type(ty)?;
            let initial_data = match op.split_once(" preset ") {
                Some((_, image)) => unpack_image(image.trim(), depth, width)?,
                None => Vec::new(),
            };
            module.memories.push(FrontendMemory {
                name: normalize_value_name(lhs),
                depth,
                width,
                read_latency: 0,
                initial_data,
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
        aggregates: &HashMap<String, Vec<Value>>,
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
            let clock = clock.split_once(" preset ").map_or(clock, |(clk, _)| clk);
            if clock.split_whitespace().count() != 1 {
                return Err(format!("Unsupported array register control: {clock}"));
            }
            let clock = resolve_clock_name(&normalize_value_name(clock), clocks);
            let (depth, width) = parse_hw_array_type(ty)?;
            let addr_width = memory_addr_width(depth);
            let start = module.write_ports.len();
            let mut updates = vec![(normalize_value_name(input), None::<Value>)];
            let mut write = |addr: Value, data: Value, guard: Option<Value>| {
                module.write_ports.push(FrontendWritePort {
                    memory: lhs.into(),
                    clock: clock.clone(),
                    addr,
                    data,
                    enable: guard.unwrap_or_else(|| literal_expr("1", 1)),
                });
            };

            // Traverse both branches of a conditional update. Only the old
            // array itself is a hold. A whole-array value replaces every row.
            while let Some((next, guard)) = updates.pop() {
                if next == lhs {
                    continue;
                }
                let gated = |condition: Value| match &guard {
                    Some(outer) => Some(binary_expr("&", outer.clone(), condition, 1)),
                    None => Some(condition),
                };
                if let Some((enable, yes, no)) = self.guards.remove(&next) {
                    let test = operand_expr(&enable, widths, Some(1), clocks)?;
                    // In a multi-port write chain, both branches share the
                    // previous update. Visit that common base only once.
                    let branch = if self
                        .inserts
                        .get(&yes)
                        .is_some_and(|(base, _, _)| base == &no)
                    {
                        Some((yes.clone(), no.clone(), test.clone()))
                    } else if self
                        .inserts
                        .get(&no)
                        .is_some_and(|(base, _, _)| base == &yes)
                    {
                        Some((no.clone(), yes.clone(), unary_expr("~", test.clone(), 1)))
                    } else {
                        None
                    };
                    if let Some((insert, base, condition)) = branch {
                        let (_, addr, data) = self.inserts.remove(&insert).unwrap();
                        write(
                            operand_expr(&addr, widths, Some(addr_width), clocks)?,
                            operand_expr(&data, widths, Some(width), clocks)?,
                            gated(condition),
                        );
                        updates.push((base, guard));
                    } else {
                        updates.push((yes, gated(test.clone())));
                        updates.push((no, gated(unary_expr("~", test, 1))));
                    }
                } else if let Some((base, addr, data)) = self.inserts.remove(&next) {
                    write(
                        operand_expr(&addr, widths, Some(addr_width), clocks)?,
                        operand_expr(&data, widths, Some(width), clocks)?,
                        guard.clone(),
                    );
                    updates.push((base, guard));
                } else if let Some(source) = module.memories.iter().find(|m| m.name == next) {
                    if source.width != width || source.depth != depth {
                        return Err(format!("Incompatible array snapshot {next} into {lhs}"));
                    }
                    // A register fed by another array captures every row on
                    // the same edge, before writes to either bank are committed.
                    for i in 0..depth {
                        let addr = literal_expr(&i.to_string(), addr_width);
                        let data = memory_read_expr(&next, addr.clone(), width);
                        write(addr, data, guard.clone());
                    }
                } else if let Some(values) = aggregates.get(&next) {
                    if values.len() != depth {
                        return Err(format!("Array {next} has the wrong length for {lhs}"));
                    }
                    for (i, value) in values.iter().enumerate() {
                        write(
                            literal_expr(&i.to_string(), addr_width),
                            value.clone(),
                            guard.clone(),
                        );
                    }
                } else {
                    return Err(format!(
                        "Unsupported update for array register {lhs}: {next}"
                    ));
                }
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
