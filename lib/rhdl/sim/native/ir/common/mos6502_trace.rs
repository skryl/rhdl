use crate::{core::CoreSimulator, extensions::Mos6502Extension};

/// Advance to successive DECODE entries, packing each PC (little endian),
/// opcode and stack pointer into one four-byte record in the caller's buffer.
pub fn run(core: &mut CoreSimulator, cpu: &mut Mos6502Extension, out: &mut [u8]) -> usize {
    let capacity = out.len() / 4;
    let mut trace = Vec::with_capacity(capacity);
    cpu.run_instructions_with_opcodes(core, capacity, &mut trace);
    for (record, &(pc, opcode, sp)) in out.chunks_exact_mut(4).zip(&trace) {
        let [lo, hi] = pc.to_le_bytes();
        record.copy_from_slice(&[lo, hi, opcode, sp]);
    }
    trace.len() * 4
}
