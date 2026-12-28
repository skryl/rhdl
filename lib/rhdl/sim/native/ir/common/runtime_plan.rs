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
        // All backends index ports, nets and registers by the same physical
        // name. A duplicate would silently replace the first slot. Memory
        // names are resolved separately, and uses may repeat freely.
        {
            let mut names = HashSet::new();
            for name in ports.iter().map(|p| p.name.as_str())
                .chain(nets.iter().map(|n| n.name.as_str()))
                .chain(regs.iter().map(|r| r.name.as_str()))
            {
                if !names.insert(name) {
                    return Err(format!("Duplicate plan signal {name}"));
                }
            }
        }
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

    // One output driven by an internal wire and a registered memory read.
    // Use the output name for the memory too. Only the signal directory is shared.
    fn signal_plan(input: &str, output: &str, wire: &str, reg: &str) -> Vec<u8> {
        fn word(data: &mut Vec<u8>, n: u32) {
            data.extend(n.to_le_bytes());
        }
        fn text(data: &mut Vec<u8>, s: &str) {
            word(data, s.len() as u32);
            data.extend_from_slice(s.as_bytes());
        }
        fn signal(data: &mut Vec<u8>, name: &str) {
            text(data, name);
            word(data, 1);
        }

        let mut data = Vec::new();
        text(&mut data, "top");
        word(&mut data, 2);
        for (name, dir) in [(input, 0), (output, 1)] {
            signal(&mut data, name);
            word(&mut data, dir);
        }
        word(&mut data, 1);
        signal(&mut data, wire);
        word(&mut data, 1);
        signal(&mut data, reg);
        text(&mut data, "0");

        word(&mut data, 4); // expressions
        for name in [input, reg, wire] {
            word(&mut data, 0); // signal
            word(&mut data, 1);
            text(&mut data, name);
        }
        word(&mut data, 8); // memory read, address expression 0
        word(&mut data, 1);
        text(&mut data, output);
        word(&mut data, 0);
        word(&mut data, 2); // assignments
        for (target, id) in [(wire, 1), (output, 2)] {
            text(&mut data, target);
            word(&mut data, id);
        }
        word(&mut data, 1); // process
        text(&mut data, reg);
        text(&mut data, input);
        word(&mut data, 3);
        word(&mut data, 0); // no asynchronous reset
        word(&mut data, 1); // memory
        signal(&mut data, output);
        word(&mut data, 2); // depth
        word(&mut data, 0); // no initial data
        word(&mut data, 0); // no write ports

        let mut bytes = b"RHDP".to_vec();
        word(&mut bytes, 1);
        word(&mut bytes, data.len() as u32);
        bytes.extend([1; 64]); // host-checked identity and checksum
        bytes.extend(data);
        bytes
    }

    #[test]
    fn rejects_duplicate_plan_signals_across_storage_classes() {
        for (input, output, wire, reg) in [
            ("x", "x", "wire", "reg"),
            ("x", "q", "x", "reg"),
            ("clk", "x", "wire", "x"),
            ("clk", "q", "x", "x"),
        ] {
            let bytes = signal_plan(input, output, wire, reg);
            assert_eq!(ModuleIR::from_plan(&bytes).unwrap_err(), "Duplicate plan signal x");
        }
    }

    #[test]
    fn accepts_distinct_plan_signals_and_a_separate_memory_namespace() {
        let bytes = signal_plan("clk", "u__q", "u__q_2", "u__q_3");
        let module = ModuleIR::from_plan(&bytes).unwrap();
        assert_eq!(module.memories[0].name, module.ports[1].name);
        assert_eq!(module.processes[0].statements[0].target, "u__q_3");
    }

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
