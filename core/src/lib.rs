//! MasterChain's platform-independent logic, shared by the Linux app (and mirroring the
//! Swift `MasterChainCore` of the macOS app): routing, volume, the 10-band EQ, gain
//! compensation, effect chains and scenes, finding JSFX plugins. Chain files are REAPER FX chains (`.RfxChain`); scene (`.mcscene`) files
//! are compatible with the macOS app.

pub mod chain;
pub mod control;
pub mod effects;
pub mod eq;
pub mod gain;
pub mod jsfx;
pub mod json;
pub mod loudness;
pub mod mixer;
pub mod osc;
pub mod plugin_formats;
pub mod routing;
pub mod reaper;
pub mod reaper_presets;
pub mod readable;
pub mod rpl;
pub mod scene;
pub mod volume;
