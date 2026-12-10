//! Remote control in the service: OSC over UDP with the commands and feedback of
//! `masterchain_core::control` (REAPER's addresses and MasterChain's own `/masterchain/…`).
//! Tracks are numbered as on the Mac, as in a REAPER project exported from the mixer (each mix,
//! then its sources); the master is outputs 1/2.

use super::*;
use masterchain_core::control::{self, Command, FxState, Strip, Target};
use masterchain_core::osc::{self, Config};
use masterchain_core::control::MidiBinding;
use std::net::{SocketAddr, ToSocketAddrs, UdpSocket};

/// Remote control's settings, where the Mac keeps them too (`remote.osc.…`).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
#[derive(Default)]
pub struct RemoteSettings {
    pub osc: OscSettings,
    pub midi: MidiSettings,
}

/// MIDI over JACK: a client "MasterChain MIDI" with an input for controls and an output for
/// feedback (motor faders, LEDs), connected to these ports if given.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct MidiSettings {
    pub enabled: bool,
    pub input: String,
    pub output: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct OscSettings {
    pub enabled: bool,
    pub port: u16,
    /// Where feedback goes; empty: back to whoever sent last.
    pub feedback_host: String,
    pub feedback_port: u16,
    /// A pattern config in REAPER's format (`.ReaperOSC`); empty: MasterChain's default.
    pub pattern_file: String,
}

impl Default for OscSettings {
    fn default() -> Self {
        Self { enabled: false, port: 8000, feedback_host: String::new(), feedback_port: 9000, pattern_file: String::new() }
    }
}

impl OscSettings {
    pub fn config(&self) -> Config {
        if self.pattern_file.is_empty() {
            return Config::default_config();
        }
        std::fs::read_to_string(&self.pattern_file).map(|t| Config::parse(&t).with_masterchain_actions()).unwrap_or_else(|_| Config::default_config())
    }
}

/// Fader position (0…1) from dB, with the curve of `gain_for_level` (gain = position²).
fn position_for_db(db: f64) -> f64 {
    if db <= -120.0 {
        0.0
    } else {
        10f64.powf(db / 20.0).sqrt().clamp(0.0, 1.0)
    }
}

fn db_for_position(position: f64) -> f64 {
    let gain = masterchain_core::volume::gain_for_level(position) as f64;
    if gain <= 0.0 {
        -150.0
    } else {
        20.0 * gain.log10()
    }
}

/// The range of the mixer's faders (mixes and sources), in dB.
const FADER_RANGE: (f64, f64) = (-60.0, 12.0);

/// A fader's position (0…1) for a level, as the Mac's mixer faders place it.
pub fn fader_position(db: f64) -> f64 {
    let (low, high) = FADER_RANGE;
    let top = 10f64.powf(high / 20.0);
    let gain = 10f64.powf(db.clamp(low, high) / 20.0);
    let bottom = (10f64.powf(low / 20.0) / top).powf(0.25);
    ((gain / top).powf(0.25) - bottom).max(0.0) / (1.0 - bottom)
}

pub fn fader_db(position: f64) -> f64 {
    let (low, high) = FADER_RANGE;
    let top = 10f64.powf(high / 20.0);
    let bottom = (10f64.powf(low / 20.0) / top).powf(0.25);
    let root = bottom + position.clamp(0.0, 1.0) * (1.0 - bottom);
    let db = 20.0 * (root.powi(4) * top).max(1e-9).log10();
    (db.clamp(low, high) * 10.0).round() / 10.0
}

/// What a remote command moves: an output pair, a mix or a source in one (indices).
#[derive(Clone, Copy)]
enum Spot {
    Pair(usize),
    Mix(usize),
    Source(usize, usize),
}

impl Service {
    fn target_pair(&self, target: Target) -> Option<usize> {
        match self.spot(target)? {
            Spot::Pair(p) => Some(p),
            _ => None,
        }
    }

    fn spot(&self, target: Target) -> Option<Spot> {
        match target {
            Target::Master => Some(Spot::Pair(0)),
            Target::Output(n) => {
                let pair = (n as usize).checked_sub(1)?;
                (pair < self.model.pair_count()).then_some(Spot::Pair(pair))
            }
            Target::Track(n) => {
                let index = (n as usize).checked_sub(1)?;
                let mixer = masterchain_core::reaper::Mixer { mixes: self.model.mixes.clone(), ..Default::default() };
                let track = control::tracks(&mixer).into_iter().nth(index)?;
                let m = self.model.mixes.iter().position(|x| x.id == track.mix)?;
                Some(match track.source {
                    None => Spot::Mix(m),
                    Some(id) => Spot::Source(m, self.model.mixes[m].sources.iter().position(|s| s.id == id)?),
                })
            }
        }
    }

    fn spot_chain(&mut self, spot: Spot) -> Option<&mut Vec<masterchain_core::effects::EffectSlot>> {
        match spot {
            Spot::Pair(p) => self.model.chains.get_mut(p),
            Spot::Mix(m) => {
                let key = self.model.mixes[m].chain_key();
                Some(self.model.mix_chains.entry(key).or_default())
            }
            Spot::Source(m, s) => {
                let key = self.model.mixes[m].sources[s].chain_key();
                Some(self.model.mix_chains.entry(key).or_default())
            }
        }
    }

    /// Runs a remote command; an error message for what can't be done.
    pub(super) fn remote_command(&mut self, command: Command) -> Result<(), String> {
        match command {
            Command::Volume { target, position, db } => match self.spot(target).ok_or("no such track")? {
                Spot::Pair(pair) => {
                    let level = position.or(db.map(position_for_db)).ok_or("no value")?;
                    self.model.volumes[pair].level = level.clamp(0.0, 1.0);
                }
                Spot::Mix(m) => {
                    let db = db.or(position.map(fader_db)).ok_or("no value")?;
                    self.model.mixes[m].volume_db = db.clamp(FADER_RANGE.0, FADER_RANGE.1);
                }
                Spot::Source(m, s) => {
                    let db = db.or(position.map(fader_db)).ok_or("no value")?;
                    self.model.mixes[m].sources[s].gain_db = db.clamp(FADER_RANGE.0, FADER_RANGE.1);
                    // linked faders follow
                    let (source, mix) = (self.model.mixes[m].sources[s].clone(), self.model.mixes[m].id);
                    self.model.mixes = masterchain_core::mixer::following_linked_gain(&self.model.mixes, &source, mix);
                }
            },
            Command::Mute { target, on } => match self.spot(target).ok_or("no such track")? {
                Spot::Pair(pair) => {
                    let volume = &mut self.model.volumes[pair];
                    volume.muted = on.unwrap_or(!volume.muted);
                }
                Spot::Mix(m) => {
                    let mix = &mut self.model.mixes[m];
                    mix.muted = on.unwrap_or(!mix.muted);
                }
                Spot::Source(m, s) => {
                    let source = &mut self.model.mixes[m].sources[s];
                    source.muted = on.unwrap_or(!source.muted);
                }
            },
            Command::Solo { target, on } => match self.spot(target).ok_or("no such track")? {
                Spot::Pair(_) => return Err("outputs have no solo".into()),
                Spot::Mix(m) => {
                    let mix = &mut self.model.mixes[m];
                    mix.solo = on.unwrap_or(!mix.solo);
                }
                Spot::Source(m, s) => {
                    let source = &mut self.model.mixes[m].sources[s];
                    source.solo = on.unwrap_or(!source.solo);
                }
            },
            Command::Pan { target, pan } => match self.spot(target).ok_or("no such track")? {
                Spot::Pair(_) => return Err("outputs have no pan".into()),
                Spot::Mix(m) => self.model.mixes[m].pan = pan.clamp(-1.0, 1.0),
                Spot::Source(m, s) => self.model.mixes[m].sources[s].pan = pan.clamp(-1.0, 1.0),
            },
            Command::ChainBypass { output, on } => {
                let pair = self.target_pair(Target::Output(output)).ok_or("no such output")?;
                let bypassed = on.unwrap_or(!self.model.chain_bypassed[pair]);
                self.model.chain_bypassed[pair] = bypassed;
            }
            Command::FxBypass { target, fx, bypassed } => {
                let spot = self.spot(target).ok_or("no such track")?;
                let slot = self.spot_chain(spot).and_then(|c| c.get_mut((fx as usize).wrapping_sub(1))).ok_or("no such effect")?;
                slot.bypassed = bypassed.unwrap_or(!slot.bypassed);
            }
            Command::FxWet { target, fx, wet } => {
                let spot = self.spot(target).ok_or("no such track")?;
                let slot = self.spot_chain(spot).and_then(|c| c.get_mut((fx as usize).wrapping_sub(1))).ok_or("no such effect")?;
                slot.wet = Some(wet.clamp(0.0, 1.0));
            }
            Command::LoadChain { output, name } => {
                self.target_pair(Target::Output(output)).ok_or("no such output")?;
                return self.handle(&format!("chain {output} {name}")).map(|_| ());
            }
            Command::Scene { name } => return self.handle(&format!("scene {name}")).map(|_| ()),
            // Not on Linux (yet): names, plugin parameters and presets, windows, safety mute.
            _ => return Err("not available on Linux".into()),
        }
        self.changed();
        Ok(())
    }

    /// The next MIDI control that comes in moves `address`.
    pub(super) fn learn_midi(&mut self, control: control::MidiControl, address: &str) {
        control::learn(&mut self.midi_bindings, control, address);
        self.learning = None;
        let _ = std::fs::write(bindings_path(&self.folders), control::write_bindings(&self.midi_bindings));
        self.message = Some(format!("{} now moves {address}.", control::control_title(control)));
        self.revision += 1;
    }

    /// What remote control reports: the outputs (output 1/2 also as master and track 1).
    pub(super) fn remote_state(&self) -> control::State {
        let outputs: Vec<Strip> = (0..self.model.pair_count())
            .map(|pair| {
                let volume = self.model.volumes[pair];
                Strip {
                    name: self.model.pair_label(pair),
                    position: volume.level,
                    db: db_for_position(volume.level),
                    muted: volume.muted,
                    fx: self.model.chains[pair]
                        .iter()
                        .map(|slot| FxState { name: crate::ui::slot_title(slot), bypassed: slot.bypassed, wet: slot.wet.unwrap_or(1.0) })
                        .collect(),
                    ..Default::default()
                }
            })
            .collect();
        let fx = |key: &str| -> Vec<FxState> {
            self.model
                .mix_chains
                .get(key)
                .map(|c| c.iter().map(|slot| FxState { name: crate::ui::slot_title(slot), bypassed: slot.bypassed, wet: slot.wet.unwrap_or(1.0) }).collect())
                .unwrap_or_default()
        };
        let mut tracks = Vec::new();
        for (m, mix) in self.model.mixes.iter().enumerate() {
            tracks.push(Strip {
                name: self.model.mix_name(m),
                position: fader_position(mix.volume_db),
                db: mix.volume_db,
                pan: mix.pan,
                muted: mix.muted,
                solo: mix.solo,
                fx: fx(&mix.chain_key()),
                ..Default::default()
            });
            for source in &mix.sources {
                tracks.push(Strip {
                    name: source.kind.title(),
                    position: fader_position(source.gain_db),
                    db: source.gain_db,
                    pan: source.pan,
                    muted: source.muted,
                    solo: source.solo,
                    fx: fx(&source.chain_key()),
                    ..Default::default()
                });
            }
        }
        control::State { tracks, outputs, chain_bypassed: self.model.chain_bypassed.clone(), safety_muted: self.safety_muted() != 0 }
    }
}

/// The learned MIDI controls, where the Mac keeps them (next to the settings).
pub(super) fn bindings_path(folders: &Folders) -> PathBuf {
    folders.settings.parent().unwrap_or(Path::new(".")).join("MIDI controls.cson")
}

pub(super) fn read_bindings(folders: &Folders) -> Vec<MidiBinding> {
    std::fs::read_to_string(bindings_path(folders)).map(|t| control::read_bindings(&t)).unwrap_or_default()
}

/// MIDI through JACK: what came in, what goes out (filled and emptied by the process callback).
struct Midi {
    _client: jack::AsyncClient<(), jack::contrib::ClosureProcessHandler<(), Box<dyn FnMut(&jack::Client, &jack::ProcessScope) -> jack::Control + Send>>>,
    incoming: Arc<Mutex<Vec<Vec<u8>>>>,
    outgoing: Arc<Mutex<Vec<Vec<u8>>>>,
}

impl Midi {
    fn open(settings: &MidiSettings) -> Result<Self, String> {
        let (client, _) = jack::Client::new("MasterChain MIDI", jack::ClientOptions::NO_START_SERVER).map_err(|e| e.to_string())?;
        let input = client.register_port("control in", jack::MidiIn::default()).map_err(|e| e.to_string())?;
        let mut output = client.register_port("feedback out", jack::MidiOut::default()).map_err(|e| e.to_string())?;
        let in_name = input.name().unwrap_or_default();
        let out_name = output.name().unwrap_or_default();
        let incoming = Arc::new(Mutex::new(Vec::new()));
        let outgoing: Arc<Mutex<Vec<Vec<u8>>>> = Arc::new(Mutex::new(Vec::new()));
        let process: Box<dyn FnMut(&jack::Client, &jack::ProcessScope) -> jack::Control + Send> = {
            let (incoming, outgoing) = (incoming.clone(), outgoing.clone());
            Box::new(move |_, ps| {
                if let Ok(mut queue) = incoming.try_lock() {
                    queue.extend(input.iter(ps).map(|e| e.bytes.to_vec()));
                }
                let mut writer = output.writer(ps);
                if let Ok(mut queue) = outgoing.try_lock() {
                    for bytes in queue.drain(..) {
                        let _ = writer.write(&jack::RawMidi { time: 0, bytes: &bytes });
                    }
                }
                jack::Control::Continue
            })
        };
        let active = client.activate_async((), jack::contrib::ClosureProcessHandler::new(process)).map_err(|e| e.to_string())?;
        if !settings.input.is_empty() {
            let _ = active.as_client().connect_ports_by_name(&settings.input, &in_name);
        }
        if !settings.output.is_empty() {
            let _ = active.as_client().connect_ports_by_name(&out_name, &settings.output);
        }
        Ok(Self { _client: active, incoming, outgoing })
    }
}

/// The remote control thread: OSC and MIDI while the settings say so (opened anew when they
/// change), commands run as they come, feedback for what changed ten times a second.
pub(super) fn start(service: Arc<Mutex<Service>>, quit: Arc<AtomicBool>) {
    std::thread::Builder::new()
        .name("masterchain-remote".into())
        .spawn(move || {
            let mut current: Option<RemoteSettings> = None;
            let mut socket: Option<UdpSocket> = None;
            let mut midi: Option<Midi> = None;
            let mut config = Config::default_config();
            let mut sender: Option<SocketAddr> = None;
            let mut last: Option<control::State> = None;
            let mut last_feedback = Instant::now();
            let mut buffer = [0u8; 65536];
            while !quit.load(Ordering::SeqCst) {
                let settings = service.lock().unwrap().remote.clone();
                if current.as_ref() != Some(&settings) {
                    socket = None;
                    midi = None;
                    last = None;
                    sender = None;
                    config = settings.osc.config();
                    if settings.osc.enabled {
                        match UdpSocket::bind(("0.0.0.0", settings.osc.port)) {
                            Ok(s) => {
                                let _ = s.set_read_timeout(Some(Duration::from_millis(10)));
                                socket = Some(s);
                            }
                            Err(e) => service.lock().unwrap().remote_error(format!("OSC couldn't listen on port {}: {e}", settings.osc.port)),
                        }
                    }
                    if settings.midi.enabled {
                        match Midi::open(&settings.midi) {
                            Ok(m) => midi = Some(m),
                            Err(e) => service.lock().unwrap().remote_error(format!("MIDI couldn't be opened: {e}")),
                        }
                    }
                    current = Some(settings.clone());
                }
                if socket.is_none() && midi.is_none() {
                    std::thread::sleep(Duration::from_millis(200));
                    continue;
                }
                let mut messages = Vec::new();
                match &socket {
                    Some(sock) => {
                        if let Ok((n, from)) = sock.recv_from(&mut buffer) {
                            sender = Some(SocketAddr::new(from.ip(), settings.osc.feedback_port));
                            messages = osc::decode(&buffer[..n]);
                        }
                    }
                    None => std::thread::sleep(Duration::from_millis(10)),
                }
                let midi_in: Vec<Vec<u8>> = midi.as_ref().map(|m| std::mem::take(&mut *m.incoming.lock().unwrap())).unwrap_or_default();
                if !messages.is_empty() || !midi_in.is_empty() {
                    let mut s = service.lock().unwrap();
                    for bytes in &midi_in {
                        if let Some(address) = s.learning.clone() {
                            if let Some((control, _)) = control::midi_control(bytes) {
                                s.learn_midi(control, &address);
                                continue;
                            }
                        }
                        messages.extend(control::midi_message(&s.midi_bindings, bytes));
                    }
                    for message in &messages {
                        if let Some(command) = control::command(&config, message) {
                            let _ = s.remote_command(command);
                        }
                    }
                }
                if last_feedback.elapsed() >= Duration::from_millis(100) {
                    last_feedback = Instant::now();
                    let (state, bindings) = {
                        let s = service.lock().unwrap();
                        (s.remote_state(), s.midi_bindings.clone())
                    };
                    let feedback = control::feedback(&config, last.as_ref(), &state);
                    last = Some(state);
                    if feedback.is_empty() {
                        continue;
                    }
                    if let Some(sock) = &socket {
                        let to = if settings.osc.feedback_host.is_empty() {
                            sender
                        } else {
                            (settings.osc.feedback_host.as_str(), settings.osc.feedback_port).to_socket_addrs().ok().and_then(|mut a| a.next())
                        };
                        if let Some(to) = to {
                            for chunk in feedback.chunks(32) {
                                let _ = sock.send_to(&osc::encode_bundle(chunk), to);
                            }
                        }
                    }
                    if let Some(m) = &midi {
                        m.outgoing.lock().unwrap().extend(control::midi_feedback(&bindings, &feedback));
                    }
                }
            }
        })
        .expect("remote control thread");
}
