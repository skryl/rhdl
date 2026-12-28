//! A Rust host for execution plans produced by the CIRCT compiler.
//! Use the same model and port interface with any compatible native engine.
#![forbid(unsafe_code)]

use circt_ffi::{Context, Operation};
use circt_plan::{Direction, PortDef};
use circt_trace::VcdTracer;
use std::ffi::CString;

pub use circt_ffi::Backend;
pub use circt_plan::Plan as Model;

/// A single simulator with checked, named I/O. Use the low-level ABI's word
/// accessors for ports wider than 128 bits.
pub struct Session<'a> {
    context: Context<'a>,
    ports: &'a [PortDef],
    name: &'a str,
    trace: Option<VcdTracer>,
}

impl<'a> Session<'a> {
    pub fn new(model: &'a Model<'_>, backend: &'a Backend) -> Result<Self, String> {
        Ok(Self {
            context: backend.create(model, 14)?,
            ports: model.ports(),
            name: model.name(),
            trace: None,
        })
    }

    fn port(&self, name: &str) -> Result<&PortDef, String> {
        let port = self
            .ports
            .iter()
            .find(|p| p.name == name)
            .ok_or_else(|| format!("Unknown port {name}"))?;
        if port.width > 128 {
            return Err(format!("Port {name} needs {} bits", port.width));
        }
        Ok(port)
    }

    pub fn poke(&mut self, name: &str, value: u128) -> Result<(), String> {
        let port = self.port(name)?;
        if port.direction != Direction::In {
            return Err(format!("{name} is not an input"));
        }
        if port.width < 128 && (value >> port.width) != 0 {
            return Err(format!("{value} exceeds {}-bit input {name}", port.width));
        }
        self.context
            .poke(&CString::new(name).map_err(|e| e.to_string())?, value)
    }

    pub fn peek(&mut self, name: &str) -> Result<u128, String> {
        self.port(name)?;
        self.context
            .peek(&CString::new(name).map_err(|e| e.to_string())?)
    }

    pub fn evaluate(&mut self) -> Result<(), String> {
        self.context.execute(Operation::Evaluate)
    }

    pub fn tick(&mut self) -> Result<(), String> {
        self.context.execute(Operation::Tick)
    }

    pub fn reset(&mut self) -> Result<(), String> {
        self.context.execute(Operation::Reset)
    }

    /// Ask the compiler backend to emit and load native code.
    pub fn compile(&mut self) -> Result<(), String> {
        self.context.execute(Operation::Compile)
    }

    /// Sample all ports into a buffered waveform at the next time step.
    pub fn sample(&mut self) -> Result<(), String> {
        let values: Vec<u128> = self
            .ports
            .iter()
            .map(|port| self.peek(&port.name))
            .collect::<Result<_, _>>()?;
        let trace = self.trace.get_or_insert_with(|| {
            let mut trace = VcdTracer::new();
            trace.init(
                self.ports.iter().map(|p| p.name.clone()).collect(),
                self.ports.iter().map(|p| p.width).collect(),
            );
            trace.set_module_name(self.name);
            trace.start();
            trace
        });
        trace.capture(&values);
        Ok(())
    }

    /// Return the waveform so far, or None until the first sample.
    pub fn vcd(&self) -> Option<String> {
        self.trace.as_ref().map(VcdTracer::to_vcd)
    }
}
