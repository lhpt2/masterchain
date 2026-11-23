//! What plays on each output channel, and output pairs.

use serde::{Deserialize, Serialize};

/// What gets played on an output channel.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[repr(u8)]
pub enum ChannelSource {
    #[default]
    Off = 0,
    Left = 1,
    Right = 2,
    /// L+R (mono sum).
    Mono = 3,
}

impl ChannelSource {
    pub const ALL: [ChannelSource; 4] = [Self::Off, Self::Left, Self::Right, Self::Mono];

    pub fn from_raw(value: i64) -> Self {
        match value {
            1 => Self::Left,
            2 => Self::Right,
            3 => Self::Mono,
            _ => Self::Off,
        }
    }

    pub fn raw(self) -> u8 {
        self as u8
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Off => "Off",
            Self::Left => "L",
            Self::Right => "R",
            Self::Mono => "L+R",
        }
    }
}

/// Routing presets.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoutingPreset {
    /// L/R on all pairs: 1=L, 2=R, 3=L, 4=R, …
    StereoAllPairs,
    /// Only 1/2, everything else off.
    FirstPairOnly,
    /// Mono sum on all outputs.
    MonoAll,
    AllOff,
}

impl RoutingPreset {
    pub fn routes(self, channel_count: usize) -> Vec<ChannelSource> {
        (0..channel_count)
            .map(|i| match self {
                Self::StereoAllPairs => {
                    if i % 2 == 0 {
                        ChannelSource::Left
                    } else {
                        ChannelSource::Right
                    }
                }
                Self::FirstPairOnly => match i {
                    0 => ChannelSource::Left,
                    1 => ChannelSource::Right,
                    _ => ChannelSource::Off,
                },
                Self::MonoAll => ChannelSource::Mono,
                Self::AllOff => ChannelSource::Off,
            })
            .collect()
    }
}

/// Adapts saved routing to the current channel count; missing entries are off. Without saved
/// routing: stereo on all pairs.
pub fn decode_routes(saved: Option<&[i64]>, channel_count: usize) -> Vec<ChannelSource> {
    match saved {
        None => RoutingPreset::StereoAllPairs.routes(channel_count),
        Some(saved) => (0..channel_count)
            .map(|i| saved.get(i).map_or(ChannelSource::Off, |v| ChannelSource::from_raw(*v)))
            .collect(),
    }
}

/// Number of output pairs (an odd last channel is its own "pair").
pub fn pair_count(channel_count: usize) -> usize {
    channel_count.div_ceil(2)
}

/// "1/2", "3/4", … or just "5" for an odd last channel.
pub fn pair_label(pair: usize, channel_count: usize) -> String {
    let first = pair * 2 + 1;
    if first < channel_count {
        format!("{}/{}", first, first + 1)
    } else {
        format!("{first}")
    }
}

/// Pairs with at least one output that isn't off (a following pair counts like its leader).
pub fn active_pairs(routes: &[ChannelSource], follows: &[Option<usize>]) -> Vec<usize> {
    let count = pair_count(routes.len());
    let routed = |p: usize| {
        routes.get(2 * p).is_some_and(|r| *r != ChannelSource::Off)
            || routes.get(2 * p + 1).is_some_and(|r| *r != ChannelSource::Off)
    };
    (0..count)
        .filter(|&p| routed(follows.get(p).copied().flatten().unwrap_or(p)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn presets() {
        use ChannelSource::*;
        assert_eq!(RoutingPreset::StereoAllPairs.routes(5), vec![Left, Right, Left, Right, Left]);
        assert_eq!(RoutingPreset::FirstPairOnly.routes(4), vec![Left, Right, Off, Off]);
        assert_eq!(RoutingPreset::MonoAll.routes(2), vec![Mono, Mono]);
    }

    #[test]
    fn decoding_adapts_to_channel_count() {
        use ChannelSource::*;
        assert_eq!(decode_routes(Some(&[1, 2, 9]), 4), vec![Left, Right, Off, Off]);
        assert_eq!(decode_routes(None, 2), vec![Left, Right]);
    }

    #[test]
    fn pairs() {
        assert_eq!(pair_count(5), 3);
        assert_eq!(pair_label(0, 4), "1/2");
        assert_eq!(pair_label(2, 5), "5");
        use ChannelSource::*;
        let routes = [Left, Right, Off, Off, Left, Right];
        assert_eq!(active_pairs(&routes, &[None, None, None]), vec![0, 2]);
        // 3/4 follows 1/2: active like its leader.
        assert_eq!(active_pairs(&routes, &[None, Some(0), None]), vec![0, 1, 2]);
    }
}
