//! Reader for the Rust backends' private execution plan. All lengths, IDs
//! and widths are little-endian u32. Expressions may refer only to earlier
//! entries. This keeps decoding iterative and prevents cyclic payloads.
use super::*;

const MAX_PAYLOAD: usize = 512 * 1024 * 1024;
const MAX_ITEMS: usize = 8 * 1024 * 1024;
const MAX_WIDTH: usize = 1 << 20;

struct Input<'a> {
    bytes: &'a [u8],
    budget: usize,
    storage: usize,
}

impl<'a> Input<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], String> {
        let value = self.bytes.get(..n).ok_or("Truncated Rust plan")?;
        self.bytes = &self.bytes[n..];
        Ok(value)
    }

    fn word(&mut self) -> Result<usize, String> {
        let mut bytes = [0; 4];
        bytes.copy_from_slice(self.take(4)?);
        Ok(u32::from_le_bytes(bytes) as usize)
    }

    fn text(&mut self) -> Result<String, String> {
        let n = self.word()?;
        let value = std::str::from_utf8(self.take(n)?).map_err(|_| "Invalid plan string")?;
        if value.is_empty() || value.contains('\0') {
            return Err("Invalid empty or NUL-containing plan string".into());
        }
        Ok(value.to_owned())
    }

    fn integer(&mut self) -> Result<String, String> {
        let value = self.text()?;
        let digits = value.strip_prefix('-').unwrap_or(&value);
        if digits.is_empty() || digits.len() > MAX_WIDTH || !digits.bytes().all(|v| v.is_ascii_digit()) {
            return Err("Invalid plan integer".into());
        }
        Ok(value)
    }

    fn width(&mut self) -> Result<usize, String> {
        let n = self.word()?;
        if !(1..=MAX_WIDTH).contains(&n) {
            return Err(format!("Invalid plan width {n}"));
        }
        Ok(n)
    }

    fn count(&mut self) -> Result<usize, String> {
        let n = self.word()?;
        if n > self.bytes.len() / 4 || n > self.budget {
            return Err("Invalid plan record count".into());
        }
        self.budget -= n;
        Ok(n)
    }

    fn list<T>(&mut self, mut item: impl FnMut(&mut Self) -> Result<T, String>) -> Result<Vec<T>, String> {
        let mut result = Vec::new();
        for _ in 0..self.count()? {
            result.push(item(self)?);
        }
        Ok(result)
    }

    fn reference(&mut self, exprs: &[ExprDef]) -> Result<ExprDef, String> {
        let id = self.word()?;
        let expr = exprs.get(id).ok_or("Unknown or forward plan expression")?;
        Ok(ExprDef::ExprRef { id, width: expr.width() })
    }

    fn expr(&mut self, exprs: &[ExprDef]) -> Result<ExprDef, String> {
        let tag = self.word()?;
        let width = self.width()?;
        let operand = |input: &mut Self| input.reference(exprs).map(Box::new);
        Ok(match tag {
            0 => ExprDef::Signal { name: self.text()?, width },
            1 => ExprDef::Literal { value: self.integer()?, width, parsed: None },
            2 => ExprDef::UnaryOp { op: self.text()?, operand: operand(self)?, width },
            3 => ExprDef::BinaryOp {
                op: self.text()?, left: operand(self)?, right: operand(self)?, width,
            },
            4 => ExprDef::Mux {
                condition: operand(self)?, when_true: operand(self)?, when_false: operand(self)?, width,
            },
            5 => {
                let base = operand(self)?;
                let low = self.word()?;
                if low >= base.width() || width > base.width() - low {
                    return Err("Slice outside plan operand".into());
                }
                ExprDef::Slice { base, low, high: low + width - 1, width }
            }
            6 => {
                let parts = self.list(|r| r.reference(exprs))?;
                if parts.iter().map(|p| p.width() as u64).sum::<u64>() != width as u64 {
                    return Err("Bad plan concat width".into());
                }
                ExprDef::Concat { parts, width }
            }
            7 => ExprDef::Resize { expr: operand(self)?, width },
            8 => ExprDef::MemRead { memory: self.text()?, addr: operand(self)?, width },
            _ => return Err(format!("Unknown plan expression {tag}")),
        })
    }

    fn process(&mut self, exprs: &[ExprDef]) -> Result<ProcessDef, String> {
        let target = self.text()?;
        let clock = Some(self.text()?);
        let expr = self.reference(exprs)?;
        let async_reset = match self.word()? {
            0 => None,
            polarity @ 1..=2 => Some(AsyncResetDef {
                signal: self.text()?,
                active_low: polarity == 2,
                values: BTreeMap::from([(target.clone(), IntegerText(self.integer()?))]),
            }),
            _ => return Err("Invalid plan reset kind".into()),
        };
        Ok(ProcessDef {
            name: target.clone(), clock, clocked: true, async_reset,
            statements: vec![SeqAssignDef { target, expr }],
        })
    }

    fn memory(&mut self) -> Result<MemoryDef, String> {
        let name = self.text()?;
        let width = self.width()?;
        let depth = self.word()?;
        let bytes = depth.checked_mul(width.div_ceil(64).max(2) * 8 + 24)
            .ok_or("Plan memory overflow")?;
        if depth == 0 || bytes > self.storage {
            return Err(format!("Invalid plan memory size for {name}"));
        }
        self.storage -= bytes;
        let mut initial_data = Vec::new();
        let count = self.count()?;
        if count > depth {
            return Err("Oversize plan memory image".into());
        }
        for _ in 0..count {
            initial_data.push(RuntimeValue::from_signed_text(&self.integer()?, width));
        }
        Ok(MemoryDef { name, width, depth, initial_data })
    }
}

impl ModuleIR {
    pub fn from_plan(bytes: &[u8]) -> Result<Self, String> {
        let mut r = Input { bytes, budget: MAX_ITEMS, storage: MAX_PAYLOAD };
        if r.take(4)? != b"RHDP" || r.word()? != 1 {
            return Err("Invalid Rust plan magic or version".into());
        }
        let size = r.word()?;
        // The host checks the requested model ID and SHA-256 before dispatch.
        if r.take(32)?.iter().all(|b| *b == 0) || r.take(32)?.iter().all(|b| *b == 0) {
            return Err("Missing Rust plan identity".into());
        }
        if size != r.bytes.len() || size > MAX_PAYLOAD {
            return Err("Invalid Rust plan length".into());
        }
        let name = r.text()?;
        let ports = r.list(|r| Ok(PortDef {
            name: r.text()?,
            width: r.width()?,
            direction: match r.word()? {
                0 => Direction::In,
                1 => Direction::Out,
                _ => return Err("Invalid plan port direction".into()),
            },
        }))?;
        let nets = r.list(|r| Ok(NetDef { name: r.text()?, width: r.width()? }))?;
        let regs = r.list(|r| Ok(RegDef {
            name: r.text()?, width: r.width()?, reset_value: r.integer()?,
        }))?;
        let mut exprs = Vec::new();
        for _ in 0..r.count()? {
            exprs.push(r.expr(&exprs)?);
        }
        let assigns = r.list(|r| Ok(AssignDef { target: r.text()?, expr: r.reference(&exprs)? }))?;
        let processes = r.list(|r| r.process(&exprs))?;
        let memories = r.list(Input::memory)?;
        let write_ports = r.list(|r| Ok(WritePortDef {
            memory: r.text()?, clock: r.text()?, addr: r.reference(&exprs)?,
            data: r.reference(&exprs)?, enable: r.reference(&exprs)?,
        }))?;
        if !r.bytes.is_empty() {
            return Err("Trailing Rust plan data".into());
        }
        let mut module = Self { name, ports, nets, regs, exprs, assigns, processes, memories, write_ports };
        module.prepare()?;
        Ok(module)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_truncated_records_and_untrusted_counts_before_allocation() {
        let mut bytes = b"RHDP\x01\0\0\0\x09\0\0\0".to_vec();
        bytes.extend([1; 64]);
        bytes.extend(b"\x01\0\0\0x\xff\xff\xff\xff");
        for end in 0..=bytes.len() {
            assert!(ModuleIR::from_plan(&bytes[..end]).is_err());
        }
    }

    #[test]
    fn rejects_forward_expression_references() {
        let mut input = Input { bytes: &[0; 4], budget: MAX_ITEMS, storage: MAX_PAYLOAD };
        assert!(input.reference(&[]).is_err());
    }
}
