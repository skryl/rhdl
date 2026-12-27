//! Game Boy execution through the shared clock scheduler and cartridge bus.

type GbWord = crate::signal_value::SignalValue;
#[path = "../../../../common/gameboy_bus.rs"]
mod bus;
mod checkpoint;
include!("../../../../common/gameboy.rs");
include!("../../../../common/gameboy_live.rs");
