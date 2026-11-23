//! Volume per output pair.

use serde::{Deserialize, Serialize};

/// Volume settings of one output pair.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairVolume {
    /// Slider position 0…1 (see `gain_for_level`).
    pub level: f64,
    pub muted: bool,
    /// Whether volume hotkeys change this pair.
    #[serde(default = "yes")]
    pub follows_volume_keys: bool,
}

fn yes() -> bool {
    true
}

impl Default for PairVolume {
    fn default() -> Self {
        Self { level: 1.0, muted: false, follows_volume_keys: true }
    }
}

/// Maps a slider level to a linear gain: squared, so the slider feels even to the ear
/// (0.5 ≈ -12 dB).
pub fn gain_for_level(level: f64) -> f32 {
    let l = level.clamp(0.0, 1.0);
    (l * l) as f32
}

impl PairVolume {
    pub fn gain(&self) -> f32 {
        if self.muted {
            0.0
        } else {
            gain_for_level(self.level)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gain_curve() {
        assert_eq!(gain_for_level(1.0), 1.0);
        assert_eq!(gain_for_level(0.5), 0.25);
        assert_eq!(gain_for_level(2.0), 1.0);
        assert_eq!(PairVolume { muted: true, ..Default::default() }.gain(), 0.0);
    }

    #[test]
    fn json_matches_the_mac_app() {
        let v: PairVolume = crate::json::from_str(r#"{"level":0.5,"muted":false,"followsVolumeKeys":false}"#).unwrap();
        assert_eq!(v.level, 0.5);
        assert!(!v.follows_volume_keys);
        let old: PairVolume = crate::json::from_str(r#"{"level":1,"muted":true}"#).unwrap();
        assert!(old.follows_volume_keys);
    }
}
