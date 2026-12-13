//! Game Boy execution through the shared clock scheduler and cartridge bus.

type GbWord = u64;
#[path = "../../../../common/gameboy_bus.rs"]
mod bus;
include!("../../../../common/gameboy.rs");
include!("../../../../common/gameboy_live.rs");
