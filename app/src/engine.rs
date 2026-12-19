//! The audio engine: one JACK client (via pipewire-jack) that takes the system mix on its two
//! inputs and plays the result on one output port per channel of the selected device. The
//! processing itself (routing, effect chains, aux outputs, volume) is MasterChain's shared
//! engine (crate masterchain-engine), the same as in the macOS app.

use masterchain_core::eq::EqProcessor;
use masterchain_core::routing::ChannelSource;
use masterchain_engine as shared;
use masterchain_ysfx::Jsfx;
use std::collections::HashMap;
use std::sync::Arc;
use uuid::Uuid;

pub const CLIENT_NAME: &str = "MasterChain";

/// An effect as the audio thread runs it.
pub enum Processor {
    /// Boxed: the filter state is large, the enum stays small.
    Eq(Box<EqProcessor>),
    /// Shared with the service, which keeps it across configurations (its state lives inside).
    Jsfx(Arc<Jsfx>),
    Lv2(Arc<masterchain_lv2::Plugin>),
    Clap(Arc<masterchain_clap::Plugin>),
    /// In a process of its own.
    Bridged(Arc<crate::bridge::BridgeAudio>),
}

/// A plugin kept by the service, as the shared engine runs it.
struct SharedPlugin(Processor);

impl shared::Plugin for SharedPlugin {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        match &mut self.0 {
            Processor::Eq(eq) => eq.process(left, right),
            Processor::Jsfx(fx) => fx.process(left, right),
            Processor::Lv2(plugin) => plugin.process(left, right),
            Processor::Clap(plugin) => plugin.process(left, right),
            Processor::Bridged(bridge) => bridge.process(left, right),
        }
    }
}

/// Loaded plugins by slot, kept by the service across configurations.
#[derive(Default)]
pub struct Plugins {
    pub jsfx: HashMap<Uuid, Arc<Jsfx>>,
    pub lv2: HashMap<Uuid, Arc<masterchain_lv2::Plugin>>,
    pub clap: HashMap<Uuid, Arc<masterchain_clap::Plugin>>,
    pub bridged: HashMap<Uuid, Arc<crate::bridge::BridgeAudio>>,
}

pub struct Effect {
    pub id: Uuid,
    pub processor: Processor,
    pub input_gain: f32,
    pub output_gain: f32,
    /// Dry/wet, 0 (dry) … 1 (wet).
    pub wet: f32,
}

impl Effect {
    fn shared(self) -> shared::Effect {
        let processor = match self.processor {
            Processor::Eq(eq) => shared::Processor::Eq(eq),
            other => shared::Processor::Plugin(Box::new(SharedPlugin(other))),
        };
        let effect = shared::Effect::new(self.id, processor, self.input_gain, self.output_gain);
        effect.stage.set_mix(self.wet);
        effect
    }
}

/// A setup as the engine runs it, built on the main thread.
pub struct Config {
    /// Source per output channel.
    pub routes: Vec<ChannelSource>,
    /// Per pair: linear gain (volume, mute).
    pub gains: Vec<f32>,
    /// Per pair: the effects that run (bypassed ones are left out); after them, at
    /// `MIX_CHAIN_BASE + m`, the mixes' chains.
    pub chains: Vec<Vec<Effect>>,
    /// The input mixer: its sources, its mixes.
    pub sources: Vec<shared::MixInput>,
    /// Per source: its input gain (linear, negative: polarity inverted).
    pub source_gains: Vec<f32>,
    pub mixes: Vec<MixConfig>,
    /// The mixes in an order where each comes after the ones playing into it.
    pub mix_order: Vec<u8>,
    /// Safety mute: the level (linear) an output goes silent above; 0: off.
    pub safety_limit: f32,
    /// Per output channel: how long it is held back (frames): delay compensation.
    pub delays: Vec<u32>,
    /// Per output channel: the gain its post-fader chain hears it at (its interface's level).
    pub post_gains: Vec<f32>,
}

/// An input mix as the engine runs it.
#[derive(Default)]
pub struct MixConfig {
    pub gain: f32,
    /// Per side (left, right): a bit per output channel it plays on.
    pub outputs: [u128; 2],
    pub sources: Vec<shared::MixSource>,
    pub balance: (f32, f32),
    /// Per side: the mixes' sides it plays into (bit 2 × mix + side).
    pub into: [u128; 2],
}

impl Config {
    pub fn new(routes: Vec<ChannelSource>, gains: Vec<f32>, chains: Vec<Vec<Effect>>) -> Self {
        Self { routes, gains, chains, sources: Vec::new(), source_gains: Vec::new(), mixes: Vec::new(), mix_order: Vec::new(), safety_limit: 0.0, delays: Vec::new(), post_gains: Vec::new() }
    }

    /// Routing and volume to the engine (live), the chains through its queue.
    fn apply(self, handle: &mut shared::Handle) {
        let params = handle.params();
        params.set_routes(&self.routes);
        let channel_gains: Vec<f32> = (0..params.channels()).map(|c| self.gains.get(c / 2).copied().unwrap_or(0.0)).collect();
        params.set_gains(&channel_gains);
        params.set_sources(&self.sources);
        params.set_source_gains(&self.source_gains);
        // The sources' RMS and loudness, for the mixer's meters.
        params.set_source_detail(true);
        // As on the Mac: the main capture's own sum plays nowhere; the mixes play it
        // ("Everything else", a source).
        params.set_main_gain(0.0);
        for m in 0..shared::MAX_MIXES {
            match self.mixes.get(m) {
                Some(mix) => {
                    params.set_mix(m, true, mix.gain, &mix.sources);
                    params.set_mix_outputs(m, mix.outputs[0], mix.outputs[1]);
                    params.set_mix_balance(m, mix.balance.0, mix.balance.1);
                    params.set_mix_into(m, mix.into[0], mix.into[1]);
                }
                None => params.set_mix(m, false, 0.0, &[]),
            }
        }
        params.set_mix_order(&self.mix_order);
        params.set_safety_limit(self.safety_limit);
        params.set_delays(&self.delays);
        params.set_post_gains(&self.post_gains);
        let chains = shared::Chains(self.chains.into_iter().map(|chain| chain.into_iter().map(Effect::shared).collect()).collect());
        let _ = handle.set_chains(chains);
    }
}

/// Levels per output channel (peak since the last read), for the meters.
pub struct Meters(Arc<shared::Params>);

impl Meters {
    /// Peaks since the last call, resetting them.
    pub fn take(&self) -> Vec<f32> {
        self.0.take_meters()
    }

    /// The engine's live values (RMS, loudness).
    pub fn params(&self) -> &shared::Params {
        &self.0
    }

    /// A mix's peaks (left, right) since the last call.
    pub fn take_mix(&self, mix: usize) -> (f32, f32) {
        self.0.take_mix_meters(mix)
    }

    /// A mix source's peaks (after its chain) since the last call.
    pub fn take_source(&self, source: usize) -> (f32, f32) {
        self.0.take_source_meters(source)
    }
}

/// The JACK ports of one block, as the shared engine reads them.
struct PortInputs<'a> {
    left: &'a [f32],
    right: &'a [f32],
    pairs: &'a [[jack::Port<jack::AudioIn>; 2]],
    apps: &'a [Vec<jack::Port<jack::AudioIn>>],
    devices: &'a [jack::Port<jack::AudioIn>],
    ps: &'a jack::ProcessScope,
}

impl shared::Inputs for PortInputs<'_> {
    fn left(&self) -> &[f32] {
        self.left
    }
    fn right(&self) -> &[f32] {
        self.right
    }
    fn pair(&self, pair: usize) -> Option<(&[f32], &[f32])> {
        self.pairs.get(pair).map(|[l, r]| (l.as_slice(self.ps), r.as_slice(self.ps)))
    }
    fn app(&self, index: usize, channel: usize) -> Option<&[f32]> {
        self.apps.get(index).and_then(|channels| channels.get(channel)).map(|c| c.as_slice(self.ps))
    }
    fn device(&self, index: usize) -> Option<&[f32]> {
        self.devices.get(index).map(|p| p.as_slice(self.ps))
    }
}

struct Process {
    input: [jack::Port<jack::AudioIn>; 2],
    /// Per pair: its own input (applications routed to just this output by a rule).
    pair_inputs: Vec<[jack::Port<jack::AudioIn>; 2]>,
    /// Per application the mixes take: its input (the monitor of its own sink).
    app_inputs: Vec<Vec<jack::Port<jack::AudioIn>>>,
    /// The input channels the mixes take (the capture device's).
    device_inputs: Vec<jack::Port<jack::AudioIn>>,
    outputs: Vec<jack::Port<jack::AudioOut>>,
    core: shared::Core,
}

impl jack::ProcessHandler for Process {
    fn process(&mut self, _: &jack::Client, ps: &jack::ProcessScope) -> jack::Control {
        let frames = ps.n_frames() as usize;
        let inputs = PortInputs { left: self.input[0].as_slice(ps), right: self.input[1].as_slice(ps), pairs: &self.pair_inputs, apps: &self.app_inputs, devices: &self.device_inputs, ps };
        let outputs = &mut self.outputs;
        self.core.process(&inputs, frames, |channel, offset, samples| {
            if let Some(port) = outputs.get_mut(channel) {
                let out = port.as_mut_slice(ps);
                let end = (offset + samples.len()).min(out.len());
                if offset < end {
                    out[offset..end].copy_from_slice(&samples[..end - offset]);
                }
            }
        });
        jack::Control::Continue
    }
}

/// What JACK tells the engine besides audio: dropouts, clients coming and going.
pub struct Notices {
    pub xruns: Arc<std::sync::atomic::AtomicU64>,
    /// Set when a client (an interface among them) appears or goes away.
    pub clients_changed: Arc<std::sync::atomic::AtomicBool>,
}

impl jack::NotificationHandler for Notices {
    fn xrun(&mut self, _: &jack::Client) -> jack::Control {
        self.xruns.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        jack::Control::Continue
    }

    fn client_registration(&mut self, _: &jack::Client, name: &str, _is_registered: bool) {
        // Our own scans (MasterChain-scan) don't count.
        if name.starts_with(CLIENT_NAME) {
            return;
        }
        self.clients_changed.store(true, std::sync::atomic::Ordering::Relaxed);
    }
}

/// A playback device as JACK shows it: a client with physical playback ports.
#[derive(Clone, Debug, PartialEq)]
pub struct Device {
    pub name: String,
    pub ports: Vec<String>,
}

/// The running engine.
pub struct Engine {
    client: jack::AsyncClient<Notices, Process>,
    /// Dropouts since the start; set when clients come or go.
    pub xruns: Arc<std::sync::atomic::AtomicU64>,
    pub clients_changed: Arc<std::sync::atomic::AtomicBool>,
    /// The main input's ports and what they're connected to (the virtual output's monitor).
    pub input_names: [String; 2],
    input_sources: [String; 2],
    /// Per pair: the ports of its own input.
    pub pair_input_names: Vec<[String; 2]>,
    /// What they're connected to (a pair's own sink's monitor).
    pair_input_sources: Vec<[String; 2]>,
    /// The mixes' inputs: per application, per input channel; and what each is connected to.
    pub app_input_names: Vec<Vec<String>>,
    app_input_sources: Vec<Vec<String>>,
    pub device_input_names: Vec<String>,
    device_input_sources: Vec<String>,
    /// Our output ports (two per pair) and what each is connected to.
    output_names: Vec<String>,
    connected: Vec<String>,
    pub channels: usize,
    handle: shared::Handle,
    pub meters: Meters,
    pub sample_rate: f64,
    pub block_size: usize,
}

impl Engine {
    /// Starts the client with an output port per channel (two per pair) and connects it: the
    /// inputs to the ports named in `input_sources`, the outputs to `destinations` (a port
    /// name per channel; empty: not connected).
    pub fn start(destinations: &[String], input_sources: &[String; 2], apps: &[usize], devices: usize, config: Config) -> Result<Self, String> {
        let (client, _) = jack::Client::new(CLIENT_NAME, jack::ClientOptions::NO_START_SERVER)
            .map_err(|e| format!("Can't connect to PipeWire/JACK: {e}"))?;
        let sample_rate = client.sample_rate() as f64;
        let block_size = (client.buffer_size() as usize).clamp(16, shared::MAX_FRAMES);
        let input = [
            client.register_port("in_L", jack::AudioIn::default()).map_err(|e| e.to_string())?,
            client.register_port("in_R", jack::AudioIn::default()).map_err(|e| e.to_string())?,
        ];
        let input_names = [input[0].name().unwrap_or_default(), input[1].name().unwrap_or_default()];
        let mut pair_inputs = Vec::new();
        for pair in 0..destinations.len().div_ceil(2) {
            pair_inputs.push([
                client.register_port(&format!("out{}_in_L", pair + 1), jack::AudioIn::default()).map_err(|e| e.to_string())?,
                client.register_port(&format!("out{}_in_R", pair + 1), jack::AudioIn::default()).map_err(|e| e.to_string())?,
            ]);
        }
        let pair_input_names: Vec<[String; 2]> = pair_inputs.iter().map(|[l, r]| [l.name().unwrap_or_default(), r.name().unwrap_or_default()]).collect();
        let mut app_inputs = Vec::new();
        for (app, &count) in apps.iter().enumerate().take(shared::MAX_APPS) {
            let mut ports = Vec::new();
            for c in 0..count.clamp(2, 16) {
                let name = match c {
                    0 => format!("app{}_in_L", app + 1),
                    1 => format!("app{}_in_R", app + 1),
                    _ => format!("app{}_in_{}", app + 1, c + 1),
                };
                ports.push(client.register_port(&name, jack::AudioIn::default()).map_err(|e| e.to_string())?);
            }
            app_inputs.push(ports);
        }
        let app_input_names: Vec<Vec<String>> = app_inputs.iter().map(|ports| ports.iter().map(|p| p.name().unwrap_or_default()).collect()).collect();
        let mut device_inputs = Vec::new();
        for c in 0..devices.min(64) {
            device_inputs.push(client.register_port(&format!("capture_{}", c + 1), jack::AudioIn::default()).map_err(|e| e.to_string())?);
        }
        let device_input_names: Vec<String> = device_inputs.iter().map(|p| p.name().unwrap_or_default()).collect();
        let channels = destinations.len();
        let mut outputs = Vec::with_capacity(channels);
        for c in 0..channels {
            outputs.push(client.register_port(&format!("out_{}", c + 1), jack::AudioOut::default()).map_err(|e| e.to_string())?);
        }
        let output_names: Vec<String> = outputs.iter().map(|p| p.name().unwrap_or_default()).collect();
        let (mut handle, core) = shared::new(channels, None);
        let meters = Meters(handle.params().clone());
        config.apply(&mut handle);
        let process = Process { input, pair_inputs, app_inputs, device_inputs, outputs, core };
        let xruns = Arc::new(std::sync::atomic::AtomicU64::new(0));
        let clients_changed = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let notices = Notices { xruns: xruns.clone(), clients_changed: clients_changed.clone() };
        let active = client.activate_async(notices, process).map_err(|e| e.to_string())?;
        let pair_input_sources = vec![[String::new(), String::new()]; pair_input_names.len()];
        let mut engine = Self {
            client: active,
            xruns,
            clients_changed,
            input_names,
            input_sources: Default::default(),
            pair_input_names,
            pair_input_sources,
            app_input_sources: app_input_names.iter().map(|n| vec![String::new(); n.len()]).collect(),
            app_input_names,
            device_input_sources: vec![String::new(); device_input_names.len()],
            device_input_names,
            output_names,
            connected: vec![String::new(); channels],
            channels,
            handle,
            meters,
            sample_rate,
            block_size,
        };
        engine.connect(destinations);
        engine.connect_input(input_sources);
        Ok(engine)
    }

    /// Connects the main input to the given ports (empty: none), changing only what differs.
    pub fn connect_input(&mut self, sources: &[String; 2]) {
        let client = self.client.as_client();
        for ((current, source), ours) in self.input_sources.iter_mut().zip(sources).zip(&self.input_names) {
            if current == source {
                continue;
            }
            if !current.is_empty() {
                let _ = client.disconnect_ports_by_name(current, ours);
            }
            if !source.is_empty() {
                let _ = client.connect_ports_by_name(source, ours);
            }
            *current = source.clone();
        }
    }

    /// Whether both sides of the main input are connected to something.
    pub fn input_connected(&self) -> bool {
        let client = self.client.as_client();
        self.input_names.iter().all(|n| client.port_by_name(n).is_some_and(|p| p.connected_count().unwrap_or(0) > 0))
    }

    /// Connects a pair's own input to the given ports (empty: none), changing only what differs.
    pub fn connect_pair_input(&mut self, pair: usize, sources: &[String; 2]) {
        let client = self.client.as_client();
        let (Some(ours), Some(current)) = (self.pair_input_names.get(pair), self.pair_input_sources.get_mut(pair)) else { return };
        for c in 0..2 {
            if current[c] == sources[c] {
                continue;
            }
            if !current[c].is_empty() {
                let _ = client.disconnect_ports_by_name(&current[c], &ours[c]);
            }
            if !sources[c].is_empty() {
                let _ = client.connect_ports_by_name(&sources[c], &ours[c]);
            }
            current[c] = sources[c].clone();
        }
    }

    /// Connects the mixes' application inputs (stereo each) and input channels to the given
    /// ports (empty: none), changing only what differs.
    pub fn connect_mix_inputs(&mut self, apps: &[Vec<String>], devices: &[String]) {
        let client = self.client.as_client();
        let link = |current: &mut String, ours: &str, source: &str| {
            if current == source {
                return;
            }
            if !current.is_empty() {
                let _ = client.disconnect_ports_by_name(current, ours);
            }
            if !source.is_empty() {
                let _ = client.connect_ports_by_name(source, ours);
            }
            *current = source.to_string();
        };
        for (i, ours) in self.app_input_names.iter().enumerate() {
            let wanted = apps.get(i).cloned().unwrap_or_default();
            for c in 0..ours.len() {
                link(&mut self.app_input_sources[i][c], &ours[c], wanted.get(c).map_or("", String::as_str));
            }
        }
        for (i, ours) in self.device_input_names.iter().enumerate() {
            let wanted = devices.get(i).cloned().unwrap_or_default();
            link(&mut self.device_input_sources[i], ours, &wanted);
        }
    }

    /// Capture ports of the physical inputs: per device (JACK client), its ports in order.
    pub fn capture_devices() -> Vec<Device> {
        let Ok((client, _)) = jack::Client::new("MasterChain-scan", jack::ClientOptions::NO_START_SERVER) else {
            return Vec::new();
        };
        let ports = client.ports(None, Some("audio"), jack::PortFlags::IS_OUTPUT | jack::PortFlags::IS_PHYSICAL);
        let mut devices: Vec<Device> = Vec::new();
        for port in ports {
            let name = port.split(':').next().unwrap_or_default().to_string();
            match devices.iter_mut().find(|d| d.name == name) {
                Some(d) => d.ports.push(port),
                None => devices.push(Device { name, ports: vec![port] }),
            }
        }
        devices
    }

    /// Connects the outputs to other ports (one per channel; empty: none), changing only what
    /// differs – without interrupting the sound.
    pub fn connect(&mut self, destinations: &[String]) {
        let client = self.client.as_client();
        for (i, ours) in self.output_names.iter().enumerate() {
            let target = destinations.get(i).cloned().unwrap_or_default();
            if self.connected[i] == target {
                continue;
            }
            if !self.connected[i].is_empty() {
                let _ = client.disconnect_ports_by_name(ours, &self.connected[i]);
            }
            if !target.is_empty() {
                let _ = client.connect_ports_by_name(ours, &target);
            }
            self.connected[i] = target;
        }
    }

    /// Hands a new configuration to the audio thread and frees the ones it gave back.
    pub fn update(&mut self, config: Config) {
        config.apply(&mut self.handle);
    }

    /// The share of the audio period JACK's graph took (percent).
    pub fn cpu_load(&self) -> f32 {
        self.client.as_client().cpu_load()
    }

    pub fn stop(self) {
        let _ = self.client.deactivate();
    }

    /// Playback devices: physical playback ports, grouped by client.
    pub fn devices() -> Vec<Device> {
        let Ok((client, _)) = jack::Client::new("MasterChain-scan", jack::ClientOptions::NO_START_SERVER) else {
            return Vec::new();
        };
        let ports = client.ports(None, Some("audio"), jack::PortFlags::IS_INPUT | jack::PortFlags::IS_PHYSICAL);
        let mut devices: Vec<Device> = Vec::new();
        for port in ports {
            let name = port.split(':').next().unwrap_or_default().to_string();
            match devices.iter_mut().find(|d| d.name == name) {
                Some(d) => d.ports.push(port),
                None => devices.push(Device { name, ports: vec![port] }),
            }
        }
        devices
    }

    /// Output ports whose names start with one of `prefixes` (e.g. a sink's monitor).
    pub fn find_ports(prefixes: &[impl AsRef<str>], suffixes: [&str; 2]) -> [String; 2] {
        let found = Self::find_port_list(prefixes, &suffixes);
        [found[0].clone(), found[1].clone()]
    }

    /// Ports of clients with these prefixes ending in each of the suffixes (empty: none).
    pub fn find_port_list(prefixes: &[impl AsRef<str>], suffixes: &[impl AsRef<str>]) -> Vec<String> {
        let Ok((client, _)) = jack::Client::new("MasterChain-scan", jack::ClientOptions::NO_START_SERVER) else {
            return Default::default();
        };
        let ports = client.ports(None, Some("audio"), jack::PortFlags::IS_OUTPUT);
        suffixes
            .iter()
            .map(|suffix| {
                ports
                    .iter()
                    .find(|p| prefixes.iter().any(|pre| p.starts_with(&format!("{}:", pre.as_ref()))) && p.ends_with(suffix.as_ref()))
                    .cloned()
                    .unwrap_or_default()
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use masterchain_core::eq::EqProfile;

    /// Needs a running JACK server, e.g. `jackd -d dummy -P 4`.
    #[test]
    #[ignore]
    fn routes_a_test_signal_through_the_chain() {
        let device = Engine::devices().into_iter().next().expect("a JACK server with playback ports");
        // A source client playing a constant signal into the engine.
        let (source, _) = jack::Client::new("source", jack::ClientOptions::NO_START_SERVER).unwrap();
        let mut out = [
            source.register_port("L", jack::AudioOut::default()).unwrap(),
            source.register_port("R", jack::AudioOut::default()).unwrap(),
        ];
        let names = [out[0].name().unwrap(), out[1].name().unwrap()];
        let source = source
            .activate_async((), jack::contrib::ClosureProcessHandler::new(move |_: &jack::Client, ps: &jack::ProcessScope| {
                out[0].as_mut_slice(ps).fill(0.5);
                out[1].as_mut_slice(ps).fill(0.25);
                jack::Control::Continue
            }))
            .unwrap();

        let pairs = device.ports.len().div_ceil(2);
        let routes: Vec<ChannelSource> = (0..device.ports.len()).map(|c| if c == 0 { ChannelSource::Left } else if c == 1 { ChannelSource::Mono } else { ChannelSource::Off }).collect();
        let eq = Effect { id: Uuid::new_v4(), processor: Processor::Eq(Box::new(EqProcessor::new(&EqProfile::flat(Uuid::new_v4()), 48_000.0))), input_gain: 1.0, output_gain: 0.5, wet: 1.0 };
        let mut chains: Vec<Vec<Effect>> = (0..pairs).map(|_| Vec::new()).collect();
        chains[0].push(eq);
        let config = Config::new(routes, vec![1.0; pairs], chains);
        let engine = Engine::start(&device.ports, &names, &[], 0, config).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(300));
        let _ = engine.meters.take();
        std::thread::sleep(std::time::Duration::from_millis(200));
        let levels = engine.meters.take();
        assert!((levels[0] - 0.25).abs() < 1e-3, "{levels:?}"); // 0.5 × output gain 0.5
        assert!((levels[1] - 0.1875).abs() < 1e-3, "{levels:?}"); // mono (0.5+0.25)/2 × 0.5
        assert!(levels[2..].iter().all(|&l| l == 0.0), "{levels:?}");
        engine.stop();
        let _ = source.deactivate();
    }
}
