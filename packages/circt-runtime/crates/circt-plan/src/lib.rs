//! Typed, host-independent decoder for the same plans used by the engines.
//! The plan header contains 4 bytes of magic, a little-endian version and
//! payload length, then a 32-byte model ID and a 32-byte payload checksum.
#![forbid(unsafe_code)]

use sha2::{Digest, Sha256};

#[path = "../../../ir/common/runtime_value.rs"]
pub mod runtime_value;
#[path = "../../../ir/common/signal_value.rs"]
pub mod signal_value;
// The shared model also contains evaluator helpers used only by the engines.
#[allow(dead_code)]
#[path = "../../../ir/common/runtime_model.rs"]
pub mod model;

pub use model::{Direction, ModuleIR, PortDef};

/// Reject corrupted or mismatched models before native execution. Like the
/// Ruby host, hash the header through the ID, then the payload. A checksum
/// detects accidental corruption. Only run models from trusted builders.
pub fn decode(bytes: &[u8], expected_id: Option<&[u8; 32]>) -> Result<ModuleIR, String> {
    let header = bytes.get(..76).ok_or("Truncated Rust plan")?;
    if &header[..4] != b"RHDP" || header[4..8] != 1u32.to_le_bytes() {
        return Err("Invalid Rust plan magic or version".into());
    }
    let size = u32::from_le_bytes(header[8..12].try_into().unwrap()) as usize;
    if size != bytes.len() - 76 || size > 512 * 1024 * 1024 {
        return Err("Invalid Rust plan length".into());
    }
    if expected_id.is_some_and(|id| *id != header[12..44]) {
        return Err("Rust plan model ID mismatch".into());
    }
    let checksum = Sha256::new()
        .chain_update(&header[..44])
        .chain_update(&bytes[76..])
        .finalize();
    if checksum[..] != header[44..] {
        return Err("Corrupt Rust plan".into());
    }
    ModuleIR::from_plan(bytes)
}

/// A validated execution plan. Only the interface is retained, since a native
/// backend loads the executable data from the original bytes.
pub struct Plan<'a> {
    bytes: &'a [u8],
    name: String,
    ports: Vec<PortDef>,
}

impl<'a> Plan<'a> {
    pub fn load(bytes: &'a [u8], expected_id: Option<&[u8; 32]>) -> Result<Self, String> {
        let module = decode(bytes, expected_id)?;
        Ok(Self {
            bytes,
            name: module.name,
            ports: module.ports,
        })
    }

    pub fn id(&self) -> [u8; 32] {
        self.bytes[12..44].try_into().unwrap()
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn ports(&self) -> &[PortDef] {
        &self.ports
    }

    pub fn port_width(&self, name: &str) -> Option<usize> {
        self.ports.iter().find(|p| p.name == name).map(|p| p.width)
    }

    pub fn bytes(&self) -> &'a [u8] {
        self.bytes
    }
}
