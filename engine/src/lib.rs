//! MasterChain's real-time processing, shared by the Linux and macOS apps.
//!
//! Per block, in this order (as the macOS app always did):
//! 1. **Routing**: each output channel gets its source – L, R or L+R of the stereo mix, or one
//!    of the device's inputs (mono). Applications routed to just one pair (Linux rules) are
//!    added to that pair's mix.
//! 2. **Effect chain** per pair, on the pair's two routed channels (pairs that follow another
//!    have none), then the pair hook (macOS: its Swift effect chain).
//! 3. **Aux outputs**: a pair that follows another gets that pair's signal after its chain.
//! 4. **Volume** per channel (ramped over the block, no zipper noise), and the meters.
//!
//! The main thread changes routing, links and volume live through [`Params`] (atomics), and
//! hands over new effect chains through a ring buffer ([`Handle::set_chains`]); the old chains
//! come back to the main thread to be freed there. Nothing is allocated or freed on the audio
//! thread.

use masterchain_core::eq::EqProcessor;
use masterchain_core::routing::ChannelSource;
use std::sync::atomic::{AtomicI16, AtomicU32, AtomicU8, Ordering};
use std::sync::Arc;
use uuid::Uuid;

/// Longest block processed at once; longer ones are processed in pieces.
pub const MAX_FRAMES: usize = 4096;

/// An effect that isn't built in (JSFX, LV2, CLAP, a plugin in its own process, …).
pub trait Plugin: Send {
    /// Processes a stereo block in place (audio thread).
    fn process(&mut self, left: &mut [f32], right: &mut [f32]);
}

pub enum Processor {
    /// Boxed: the filter state is large, the enum stays small.
    Eq(Box<EqProcessor>),
    Plugin(Box<dyn Plugin>),
}

pub struct Effect {
    /// The slot's ID: an effect that stays across new chains keeps its filter memory.
    pub id: Uuid,
    pub processor: Processor,
    pub input_gain: f32,
    pub output_gain: f32,
}

impl Effect {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        if self.input_gain != 1.0 {
            left.iter_mut()
                .chain(right.iter_mut())
                .for_each(|s| *s *= self.input_gain);
        }
        match &mut self.processor {
            Processor::Eq(eq) => eq.process(left, right),
            Processor::Plugin(plugin) => plugin.process(left, right),
        }
        if self.output_gain != 1.0 {
            left.iter_mut()
                .chain(right.iter_mut())
                .for_each(|s| *s *= self.output_gain);
        }
    }

    fn continue_from(&mut self, previous: &Effect) {
        if let (Processor::Eq(new), Processor::Eq(old)) = (&mut self.processor, &previous.processor)
        {
            new.continue_from(old);
        }
    }
}

/// The effect chains, per pair (bypassed effects left out).
#[derive(Default)]
pub struct Chains(pub Vec<Vec<Effect>>);

impl Chains {
    /// Keeps the filter memory of effects that stay (by slot ID), so changes don't click.
    fn continue_from(&mut self, previous: &Chains) {
        for effect in self.0.iter_mut().flatten() {
            if let Some(old) = previous.0.iter().flatten().find(|e| e.id == effect.id) {
                effect.continue_from(old);
            }
        }
    }
}

/// What changes live: routing, aux links, volume; and the meters. Written by the main thread,
/// read by the audio thread (and the meters the other way round).
pub struct Params {
    routes: Vec<AtomicU8>,
    /// Per pair: the pair it follows, or -1.
    follows: Vec<AtomicI16>,
    /// Per channel: linear gain (volume, mute), as f32 bits.
    gains: Vec<AtomicU32>,
    /// Per channel: peak since the last read, as f32 bits.
    meters: Vec<AtomicU32>,
}

impl Params {
    fn new(channels: usize) -> Self {
        Self {
            routes: (0..channels).map(|_| AtomicU8::new(0)).collect(),
            follows: (0..channels.div_ceil(2))
                .map(|_| AtomicI16::new(-1))
                .collect(),
            gains: (0..channels)
                .map(|_| AtomicU32::new(1f32.to_bits()))
                .collect(),
            meters: (0..channels).map(|_| AtomicU32::new(0)).collect(),
        }
    }

    /// How many channels the engine was made for.
    pub fn channels(&self) -> usize {
        self.routes.len()
    }

    /// Source per channel; channels without an entry are off.
    pub fn set_routes(&self, routes: &[ChannelSource]) {
        for (c, route) in self.routes.iter().enumerate() {
            route.store(routes.get(c).map_or(0, |r| r.raw()), Ordering::Relaxed);
        }
    }

    /// Per pair: the pair it follows (`None`: its own routing and chain).
    pub fn set_follows(&self, follows: &[Option<usize>]) {
        for (p, follow) in self.follows.iter().enumerate() {
            let leader = follows
                .get(p)
                .copied()
                .flatten()
                .and_then(|l| i16::try_from(l).ok())
                .unwrap_or(-1);
            follow.store(leader, Ordering::Relaxed);
        }
    }

    /// Linear gain per channel; channels without an entry play at 1.
    pub fn set_gains(&self, gains: &[f32]) {
        for (c, gain) in self.gains.iter().enumerate() {
            gain.store(
                gains.get(c).copied().unwrap_or(1.0).to_bits(),
                Ordering::Relaxed,
            );
        }
    }

    /// Peaks per channel since the last call, resetting them.
    pub fn take_meters(&self) -> Vec<f32> {
        self.meters
            .iter()
            .map(|m| f32::from_bits(m.swap(0, Ordering::Relaxed)))
            .collect()
    }

    fn route(&self, channel: usize) -> ChannelSource {
        ChannelSource::from_raw(
            self.routes
                .get(channel)
                .map_or(0, |r| r.load(Ordering::Relaxed)) as i64,
        )
    }

    fn follow(&self, pair: usize) -> Option<usize> {
        let leader = self.follows.get(pair)?.load(Ordering::Relaxed);
        usize::try_from(leader).ok()
    }

    fn gain(&self, channel: usize) -> f32 {
        self.gains
            .get(channel)
            .map_or(0.0, |g| f32::from_bits(g.load(Ordering::Relaxed)))
    }

    fn raise_meter(&self, channel: usize, peak: f32) {
        if let Some(m) = self.meters.get(channel) {
            if peak > f32::from_bits(m.load(Ordering::Relaxed)) {
                m.store(peak.to_bits(), Ordering::Relaxed);
            }
        }
    }
}

/// What a block is made from, as the platform has it.
pub trait Inputs {
    /// The stereo mix (system output, captured).
    fn left(&self) -> &[f32];
    fn right(&self) -> &[f32];
    /// The device's input channel `index`, if it has one.
    fn device(&self, _index: usize) -> Option<&[f32]> {
        None
    }
    /// Applications routed to just this pair (Linux rules), stereo.
    fn pair(&self, _pair: usize) -> Option<(&[f32], &[f32])> {
        None
    }
}

/// Called per pair after its effects, on its two channels (audio thread).
pub type PairHook = Box<dyn FnMut(usize, &mut [f32], &mut [f32]) + Send>;

/// The main thread's side.
pub struct Handle {
    params: Arc<Params>,
    outgoing: rtrb::Producer<Box<Chains>>,
    retired: rtrb::Consumer<Box<Chains>>,
}

impl Handle {
    pub fn params(&self) -> &Arc<Params> {
        &self.params
    }

    /// Hands new chains to the audio thread (and frees those it is done with). Gives them back
    /// if the queue is full (the audio thread isn't running).
    pub fn set_chains(&mut self, chains: Chains) -> Result<(), Chains> {
        self.collect();
        self.outgoing
            .push(Box::new(chains))
            .map_err(|rtrb::PushError::Full(c)| *c)
    }

    /// Frees chains the audio thread has replaced.
    pub fn collect(&mut self) {
        while self.retired.pop().is_ok() {}
    }
}

/// The audio thread's side.
pub struct Core {
    params: Arc<Params>,
    chains: Box<Chains>,
    incoming: rtrb::Consumer<Box<Chains>>,
    retired: rtrb::Producer<Box<Chains>>,
    hook: Option<PairHook>,
    /// One block per channel.
    buffers: Vec<Vec<f32>>,
    /// The right side of a mono "pair" (odd last channel): discarded.
    spare: Vec<f32>,
    /// Gains reached at the end of the last block (NaN: none yet, start at the target).
    current_gains: Vec<f32>,
}

/// An engine for up to `channels` output channels; `hook` runs per pair after its chain.
pub fn new(channels: usize, hook: Option<PairHook>) -> (Handle, Core) {
    let params = Arc::new(Params::new(channels));
    let (outgoing, incoming) = rtrb::RingBuffer::new(16);
    let (retired_tx, retired) = rtrb::RingBuffer::new(64);
    let handle = Handle {
        params: params.clone(),
        outgoing,
        retired,
    };
    let core = Core {
        params,
        chains: Box::default(),
        incoming,
        retired: retired_tx,
        hook,
        buffers: (0..channels).map(|_| vec![0.0; MAX_FRAMES]).collect(),
        spare: vec![0.0; MAX_FRAMES],
        current_gains: vec![f32::NAN; channels],
    };
    (handle, core)
}

fn slice(data: &[f32], offset: usize, n: usize) -> &[f32] {
    let start = offset.min(data.len());
    &data[start..(offset + n).min(data.len())]
}

/// Adds a stereo source to a channel as its route takes it (L, R or L+R; inputs: nothing).
fn add_routed(route: ChannelSource, left: &[f32], right: &[f32], out: &mut [f32]) {
    match route {
        ChannelSource::Left => out.iter_mut().zip(left).for_each(|(o, x)| *o += x),
        ChannelSource::Right => out.iter_mut().zip(right).for_each(|(o, x)| *o += x),
        ChannelSource::Mono => out
            .iter_mut()
            .zip(left.iter().zip(right))
            .for_each(|(o, (a, b))| *o += 0.5 * (a + b)),
        ChannelSource::Off | ChannelSource::Input(_) => {}
    }
}

impl Core {
    /// Processes `frames` frames; `write(channel, offset, samples)` receives the result of each
    /// output channel, in pieces of at most [`MAX_FRAMES`]. Channels beyond what the engine was
    /// made for get nothing (the caller silences them).
    pub fn process(
        &mut self,
        inputs: &impl Inputs,
        frames: usize,
        mut write: impl FnMut(usize, usize, &[f32]),
    ) {
        while let Ok(mut next) = self.incoming.pop() {
            next.continue_from(&self.chains);
            let old = std::mem::replace(&mut self.chains, next);
            // If the return queue is full the old chains leak rather than being freed here.
            if let Err(rtrb::PushError::Full(old)) = self.retired.push(old) {
                std::mem::forget(old);
            }
        }
        let mut offset = 0;
        while offset < frames {
            let n = (frames - offset).min(MAX_FRAMES);
            self.block(inputs, offset, n);
            for (c, buffer) in self.buffers.iter().enumerate() {
                write(c, offset, &buffer[..n]);
            }
            offset += n;
        }
    }

    fn block(&mut self, inputs: &impl Inputs, offset: usize, n: usize) {
        let params = &*self.params;
        let channels = self.buffers.len();
        let pairs = channels.div_ceil(2);
        let (left, right) = (
            slice(inputs.left(), offset, n),
            slice(inputs.right(), offset, n),
        );

        // 1. Routing (at unity gain).
        for (c, buffer) in self.buffers.iter_mut().enumerate() {
            let out = &mut buffer[..n];
            let route = params.route(c);
            let filled = match route {
                ChannelSource::Left => copy(left, out),
                ChannelSource::Right => copy(right, out),
                ChannelSource::Mono => {
                    let m = n.min(left.len()).min(right.len());
                    for i in 0..m {
                        out[i] = (left[i] + right[i]) * 0.5;
                    }
                    m
                }
                ChannelSource::Input(index) => inputs
                    .device(index as usize)
                    .map_or(0, |d| copy(slice(d, offset, n), out)),
                ChannelSource::Off => 0,
            };
            out[filled..].fill(0.0);
            if params.follow(c / 2).is_none() {
                if let Some((pl, pr)) = inputs.pair(c / 2) {
                    add_routed(route, slice(pl, offset, n), slice(pr, offset, n), out);
                }
            }
        }

        // 2. Effect chain per pair (pairs that follow another have none).
        for pair in 0..pairs {
            if params.follow(pair).is_some() {
                continue;
            }
            let effects = self.chains.0.get_mut(pair);
            if effects.as_ref().is_none_or(|e| e.is_empty()) && self.hook.is_none() {
                continue;
            }
            let (l, r) = if 2 * pair + 1 < channels {
                let (a, b) = self.buffers.split_at_mut(2 * pair + 1);
                (&mut a[2 * pair][..n], &mut b[0][..n])
            } else {
                self.spare[..n].fill(0.0);
                (&mut self.buffers[2 * pair][..n], &mut self.spare[..n])
            };
            for effect in effects.into_iter().flatten() {
                effect.process(l, r);
            }
            if let Some(hook) = &mut self.hook {
                hook(pair, l, r);
            }
        }

        // 3. Aux outputs: a pair that follows another gets that pair's signal after its chain
        //    (before its volume), and its own applications on top.
        for pair in 0..pairs {
            let Some(leader) = params.follow(pair) else {
                continue;
            };
            if leader >= pairs || leader == pair || params.follow(leader).is_some() {
                continue;
            }
            let leader_right = if 2 * leader + 1 < channels {
                2 * leader + 1
            } else {
                2 * leader
            };
            for (c, source) in [(2 * pair, 2 * leader), (2 * pair + 1, leader_right)] {
                if c >= channels {
                    continue;
                }
                let (src, dst) = if source < c {
                    let (a, b) = self.buffers.split_at_mut(c);
                    (&a[source][..n], &mut b[0][..n])
                } else {
                    let (a, b) = self.buffers.split_at_mut(source);
                    (&b[0][..n], &mut a[c][..n])
                };
                dst.copy_from_slice(src);
                if let Some((pl, pr)) = inputs.pair(pair) {
                    add_routed(
                        params.route(c),
                        slice(pl, offset, n),
                        slice(pr, offset, n),
                        dst,
                    );
                }
            }
        }

        // 4. Volume, ramped over the block; meters.
        for (c, buffer) in self.buffers.iter_mut().enumerate() {
            let target = params.gain(c);
            let start = if self.current_gains[c].is_nan() {
                target
            } else {
                self.current_gains[c]
            };
            let step = (target - start) / n.max(1) as f32;
            let mut peak = 0f32;
            for (i, s) in buffer[..n].iter_mut().enumerate() {
                *s *= start + step * i as f32;
                peak = peak.max(s.abs());
            }
            self.current_gains[c] = target;
            params.raise_meter(c, peak);
        }
    }
}

fn copy(source: &[f32], out: &mut [f32]) -> usize {
    let m = out.len().min(source.len());
    out[..m].copy_from_slice(&source[..m]);
    m
}

#[cfg(test)]
mod tests;
