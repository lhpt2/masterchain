//! What plays on each output channel, and output pairs.

use serde::{Deserialize, Serialize};

/// What gets played on an output channel: a side of the stereo mix (or both), one input
/// channel of the audio device (mono), or a side of an input mix.
///
/// Stored as a number, as in the macOS app: 0 off, 1 L, 2 R, 3 L+R, 64–127 the inputs
/// (64 = input 1), from 128 on the input mixes' sides (128 = mix 1 L, 129 = mix 1 R). Unknown
/// numbers play nothing.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
pub enum ChannelSource {
    #[default]
    Off,
    Left,
    Right,
    /// L+R (mono sum).
    Mono,
    /// An input channel of the device (0-based), mono.
    Input(u8),
    /// A side of an input mix (0-based), after the mix's effect chain.
    Mix { mix: u8, right: bool },
}

/// Raw value of the first input (input 1).
pub const FIRST_INPUT: u8 = 64;
/// Raw value of the first input mix's left side (mix 1 L).
pub const FIRST_MIX: u8 = 128;

impl ChannelSource {
    /// The sources from the stereo mix.
    pub const ALL: [ChannelSource; 4] = [Self::Off, Self::Left, Self::Right, Self::Mono];

    pub fn from_raw(value: i64) -> Self {
        match value {
            1 => Self::Left,
            2 => Self::Right,
            3 => Self::Mono,
            v if (FIRST_INPUT as i64..FIRST_MIX as i64).contains(&v) => Self::Input(v as u8 - FIRST_INPUT),
            v if (FIRST_MIX as i64..=u8::MAX as i64).contains(&v) => {
                let n = v as u8 - FIRST_MIX;
                Self::Mix { mix: n / 2, right: n % 2 == 1 }
            }
            _ => Self::Off,
        }
    }

    pub fn raw(self) -> u8 {
        match self {
            Self::Off => 0,
            Self::Left => 1,
            Self::Right => 2,
            Self::Mono => 3,
            Self::Input(n) => FIRST_INPUT.saturating_add(n.min(FIRST_MIX - FIRST_INPUT - 1)),
            Self::Mix { mix, right } => FIRST_MIX.saturating_add(mix.saturating_mul(2)).saturating_add(right as u8),
        }
    }

    pub fn label(self) -> String {
        match self {
            Self::Off => "Off".into(),
            Self::Left => "L".into(),
            Self::Right => "R".into(),
            Self::Mono => "L+R".into(),
            Self::Input(n) => format!("In {}", n as usize + 1),
            Self::Mix { mix, right } => format!("Mix {} {}", mix as usize + 1, if right { "R" } else { "L" }),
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
