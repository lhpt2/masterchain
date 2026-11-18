//! The virtual output every application plays to: a PipeWire null sink ("MasterChain Input"),
//! made the default output while MasterChain runs. Its monitor feeds the engine's inputs, so
//! the system mix reaches MasterChain once, with no duplicate path to the hardware.
//!
//! Uses `pactl` (pipewire-pulse), which every PipeWire desktop has.

use std::process::Command;

pub const SINK_NAME: &str = "masterchain_input";
pub const SINK_DESCRIPTION: &str = "MasterChain Input";

pub struct VirtualSink {
    module: Option<String>,
    previous_default: Option<String>,
}

fn pactl(args: &[&str]) -> Result<String, String> {
    let output = Command::new("pactl").args(args).output().map_err(|e| format!("pactl: {e}"))?;
    if output.status.success() {
        Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
    } else {
        Err(String::from_utf8_lossy(&output.stderr).trim().to_string())
    }
}

/// The current default output (sink name).
pub fn default_sink() -> Option<String> {
    pactl(&["get-default-sink"]).ok().filter(|s| !s.is_empty())
}

/// A sink's description (what desktops and pipewire-jack show as its name).
pub fn sink_description(name: &str) -> Option<String> {
    let list = pactl(&["list", "sinks"]).ok()?;
    let mut current = false;
    for line in list.lines().map(str::trim) {
        if let Some(n) = line.strip_prefix("Name: ") {
            current = n == name;
        } else if let Some(d) = line.strip_prefix("Description: ").filter(|_| current) {
            return Some(d.to_string());
        }
    }
    None
}

impl VirtualSink {
    /// Creates the sink (or reuses one left over) and, if asked, makes it the default output.
    pub fn create(make_default: bool) -> Result<Self, String> {
        let exists = pactl(&["list", "short", "sinks"])?.lines().any(|l| l.split('\t').nth(1) == Some(SINK_NAME));
        let module = if exists {
            // Left over from a crash: take it over, so it's removed again on quit.
            pactl(&["list", "short", "modules"])
                .unwrap_or_default()
                .lines()
                .find(|l| l.contains(&format!("sink_name={SINK_NAME}")))
                .and_then(|l| l.split('\t').next())
                .map(str::to_string)
        } else {
            let id = pactl(&[
                "load-module",
                "module-null-sink",
                &format!("sink_name={SINK_NAME}"),
                "channels=2",
                "channel_map=front-left,front-right",
                &format!("sink_properties=device.description=\"{SINK_DESCRIPTION}\""),
            ])?;
            Some(id)
        };
        let mut sink = Self { module, previous_default: None };
        if make_default {
            sink.make_default()?;
        }
        Ok(sink)
    }

    pub fn make_default(&mut self) -> Result<(), String> {
        let current = pactl(&["get-default-sink"]).unwrap_or_default();
        if current != SINK_NAME {
            self.previous_default = Some(current).filter(|c| !c.is_empty());
            pactl(&["set-default-sink", SINK_NAME])?;
        }
        Ok(())
    }

    /// Gives the default output back (to the one before MasterChain).
    pub fn restore_default(&mut self) {
        let previous = self.previous_default.take().or_else(|| {
            // Unknown (e.g. after a crash): any other sink rather than a silent one.
            if pactl(&["get-default-sink"]).ok()? != SINK_NAME {
                return None;
            }
            pactl(&["list", "short", "sinks"])
                .ok()?
                .lines()
                .filter_map(|l| l.split('\t').nth(1))
                .find(|name| *name != SINK_NAME)
                .map(str::to_string)
        });
        if let Some(previous) = previous {
            let _ = pactl(&["set-default-sink", &previous]);
        }
    }

    /// JACK port name prefixes the sink's monitor can have under pipewire-jack.
    pub fn port_prefixes() -> [&'static str; 2] {
        [SINK_DESCRIPTION, SINK_NAME]
    }
}

impl Drop for VirtualSink {
    fn drop(&mut self) {
        self.restore_default();
        if let Some(module) = self.module.take() {
            let _ = pactl(&["unload-module", &module]);
        }
    }
}
