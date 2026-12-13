//! Several interfaces as one output device of MasterChain's own ("MasterChain Combined"), as on
//! the Mac – inside MasterChain only (no PipeWire node): its channels in the order chosen in
//! Settings → Audio, each on an interface's channel or a placeholder. An interface that isn't
//! there keeps its channels (silent, or on the fallback), so the channels after it keep their
//! numbers: routing, chains and scenes stay right.

use serde::{Deserialize, Serialize};

/// The device name outputs use to play on the combination.
pub const NAME: &str = "MasterChain Combined";

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Member {
    /// The interface (its JACK client name).
    pub name: String,
    /// Its output channels as last seen (kept for when it isn't there).
    pub output_names: Vec<String>,
}

/// One of the combined device's channels: an interface and its channel (0-based), or none (a
/// placeholder); and your name for it.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Channel {
    pub device: Option<String>,
    pub index: usize,
    pub name: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Combination {
    pub enabled: bool,
    pub members: Vec<Member>,
    pub channels: Vec<Channel>,
}

impl Combination {
    /// The members' channels one after the other.
    pub fn in_order(members: &[Member]) -> Vec<Channel> {
        members.iter().flat_map(|m| (0..m.output_names.len()).map(|i| Channel { device: Some(m.name.clone()), index: i, name: String::new() })).collect()
    }

    /// Each interface channel on one channel only: the others that had it become placeholders.
    /// `keeping`: the one that keeps it (just put there); else the first.
    pub fn unique(channels: &mut [Channel], keeping: Option<usize>) {
        let mut taken = std::collections::HashSet::new();
        if let Some(k) = keeping.and_then(|k| channels.get(k)) {
            if let Some(d) = &k.device {
                taken.insert((d.clone(), k.index));
            }
        }
        for (n, channel) in channels.iter_mut().enumerate() {
            if Some(n) == keeping {
                continue;
            }
            if let Some(d) = &channel.device {
                if !taken.insert((d.clone(), channel.index)) {
                    channel.device = None;
                }
            }
        }
    }

    /// Adds an interface at the end; its channels (those on none yet) after the others.
    pub fn add_member(&mut self, member: Member) {
        if self.members.iter().any(|m| m.name == member.name) {
            return;
        }
        let new: Vec<Channel> = Self::in_order(std::slice::from_ref(&member)).into_iter().filter(|c| !self.channels.iter().any(|o| o.device == c.device && o.index == c.index)).collect();
        self.members.push(member);
        self.channels.extend(new);
    }

    /// Removes an interface: its channels become placeholders (the numbers stay).
    pub fn remove_member(&mut self, name: &str) {
        self.members.retain(|m| m.name != name);
        for c in &mut self.channels {
            if c.device.as_deref() == Some(name) {
                c.device = None;
            }
        }
    }

    /// The channels anew from the members in order (names kept by number).
    pub fn rebuild(&mut self) {
        let names: Vec<String> = self.channels.iter().map(|c| c.name.clone()).collect();
        self.channels = Self::in_order(&self.members);
        for (c, name) in self.channels.iter_mut().zip(names) {
            c.name = name;
        }
    }

    /// Where a combined channel plays: (interface, its channel); none for a placeholder.
    pub fn place(&self, channel: usize) -> Option<(&str, usize)> {
        let c = self.channels.get(channel)?;
        Some((c.device.as_deref()?, c.index))
    }

    /// Names of the channels as shown: yours, else the interface's channel, else "Placeholder".
    pub fn channel_names(&self) -> Vec<String> {
        self.channels.iter().map(|c| {
            if !c.name.is_empty() {
                return c.name.clone();
            }
            match &c.device {
                Some(d) => {
                    let port = self.members.iter().find(|m| &m.name == d).and_then(|m| m.output_names.get(c.index)).cloned().unwrap_or_else(|| format!("{}", c.index + 1));
                    format!("{d} · {port}")
                }
                None => "Placeholder".into(),
            }
        }).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn member(name: &str, n: usize) -> Member {
        Member { name: name.into(), output_names: (0..n).map(|i| format!("out{i}")).collect() }
    }

    #[test]
    fn members_in_order_and_placeholders_keep_numbers() {
        let mut c = Combination::default();
        c.add_member(member("A", 2));
        c.add_member(member("B", 4));
        assert_eq!(c.channels.len(), 6);
        assert_eq!(c.place(2), Some(("B", 0)));
        c.remove_member("A");
        assert_eq!(c.channels.len(), 6);
        assert_eq!(c.place(0), None);
        assert_eq!(c.place(5), Some(("B", 3)));
    }

    #[test]
    fn an_interface_channel_on_one_channel_only() {
        let mut c = Combination::default();
        c.add_member(member("A", 2));
        c.channels[1].device = Some("A".into());
        c.channels[1].index = 0;
        Combination::unique(&mut c.channels, Some(1));
        assert_eq!(c.place(0), None);
        assert_eq!(c.place(1), Some(("A", 0)));
    }
}
