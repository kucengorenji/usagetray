//! Core logic shared by the UsageTray terminal app and macOS menu bar app.

pub mod core;
pub mod demo;
pub mod discovery;
pub mod fmt;
pub mod limits;
pub mod live;
pub mod model;
pub mod platform;
pub mod pricing;
pub mod probe;
pub mod profiles;
pub mod rules;
pub mod state;
pub mod store;
pub mod usage;
pub mod util;
#[cfg(windows)]
pub mod wsl;

pub use crate::core::{Core, CoreOptions, UsageReport};
pub use crate::state::StateDto;
