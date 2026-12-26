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

/// A firreg preset and a constant bitcast store address zero in the low
/// bits. Extract each word in place, including non-aligned words wider than
/// a host integer. Omitted high words of hexadecimal images are zero.
pub(super) fn unpack_image(text: &str, depth: usize, width: usize) -> Result<Vec<Value>, String> {
    use std::fmt::Write;

    if width == 0 || depth == 0 {
        return Err(format!("Unsupported memory image type: {depth} x {width}"));
    }
    let mut bits = depth.checked_mul(width).ok_or("Invalid memory size")?;
    if text == "0" || text == "false" {
        return Ok(Vec::new());
    }
    if let Some(hex) = text.strip_prefix("0x") {
        if hex.is_empty() || !hex.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return Err(format!("Invalid hexadecimal memory image: {text}"));
        }
        bits = bits.min(hex.len().saturating_mul(4));
    } else {
        let digits = text.strip_prefix('-').unwrap_or(text);
        if digits.is_empty() || !digits.bytes().all(|byte| byte.is_ascii_digit()) {
            return Err(format!("Invalid memory image: {text}"));
        }
    }

    let packed = RuntimeValue::from_signed_text(text, bits);
    let mut image = Vec::new();
    for start in (0..bits).step_by(width) {
        let mut word = String::from("0x");
        for offset in (0..width).step_by(64).rev() {
            let pos = start + offset;
            let shift = pos % 64;
            let mut limb = packed.word(bits, pos / 64) >> shift;
            if shift != 0 {
                limb |= packed.word(bits, pos / 64 + 1) << (64 - shift);
            }
            if width - offset < 64 {
                limb &= (1 << (width - offset)) - 1;
            }
            write!(word, "{limb:016x}").unwrap();
        }
        image.push(Value::String(word));
    }
    Ok(image)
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unpack_crosses_limb_and_row_boundaries_without_sign_extension() {
        // Bits 0, 128 and 129. The final two rows are implicitly zero.
        let packed = format!("0x3{:032x}", 1);
        let image = unpack_image(&packed, 4, 129).unwrap();
        assert_eq!(image.len(), 2);
        let row = |i: usize| RuntimeValue::from_signed_text(image[i].as_str().unwrap(), 129);
        assert_eq!(row(0).low_u128(), 1);
        assert_eq!(row(0).word(129, 2), 1);
        assert_eq!(row(1).low_u128(), 1);
        assert_eq!(row(1).word(129, 2), 0);
        assert!(unpack_image("0", 65_536, 257).unwrap().is_empty());
    }

    #[test]
    fn unpack_signed_and_hex_images_agree_at_the_declared_width() {
        // -2 in 15 bits, packed into three five-bit rows.
        let signed = unpack_image("-2", 3, 5).unwrap();
        assert_eq!(signed, unpack_image("0x7ffe", 3, 5).unwrap());
        let words = signed.iter().map(|v| {
            RuntimeValue::from_signed_text(v.as_str().unwrap(), 5).low_u128()
        });
        assert_eq!(words.collect::<Vec<_>>(), [30, 31, 31]);
    }

    #[test]
    fn unpack_rejects_malformed_images_and_dimensions() {
        for text in ["", "-", "0x", "0xzz", "123.4"] {
            assert!(unpack_image(text, 4, 8).is_err());
        }
        for (depth, width) in [(0, 1), (1, 0), (usize::MAX, 2)] {
            assert!(unpack_image("0", depth, width).is_err());
        }
    }
}
