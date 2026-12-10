//! Remote control in the service: OSC over UDP with the commands and feedback of
//! `masterchain_core::control` (REAPER's addresses and MasterChain's own `/masterchain/…`).
//! On Linux there is no mixer: tracks are the output pairs (track 1 = outputs 1/2 = master).

use super::*;
use masterchain_core::control::{self, Command, FxState, Strip, Target};
use masterchain_core::osc::{self, Config};
use std::net::{SocketAddr, ToSocketAddrs, UdpSocket};

/// Remote control's settings, where the Mac keeps them too (`remote.osc.…`).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RemoteSettings {
    pub osc: OscSettings,
}

impl Default for RemoteSettings {
    fn default() -> Self {
        Self { osc: OscSettings::default() }
    }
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

impl Service {
    fn target_pair(&self, target: Target) -> Option<usize> {
        let pair = match target {
            Target::Master => 0,
            Target::Track(n) | Target::Output(n) => (n as usize).checked_sub(1)?,
        };
        (pair < self.model.pair_count()).then_some(pair)
    }

    /// Runs a remote command; an error message for what can't be done.
    pub(super) fn remote_command(&mut self, command: Command) -> Result<(), String> {
        match command {
            Command::Volume { target, position, db } => {
                let pair = self.target_pair(target).ok_or("no such output")?;
                let level = position.or(db.map(position_for_db)).ok_or("no value")?;
                self.model.volumes[pair].level = level.clamp(0.0, 1.0);
            }
            Command::Mute { target, on } => {
                let pair = self.target_pair(target).ok_or("no such output")?;
                let volume = &mut self.model.volumes[pair];
                volume.muted = on.unwrap_or(!volume.muted);
            }
            Command::ChainBypass { output, on } => {
                let pair = self.target_pair(Target::Output(output)).ok_or("no such output")?;
                let bypassed = on.unwrap_or(!self.model.chain_bypassed[pair]);
                self.model.chain_bypassed[pair] = bypassed;
            }
            Command::FxBypass { target, fx, bypassed } => {
                let pair = self.target_pair(target).ok_or("no such output")?;
                let slot = self.model.chains[pair].get_mut((fx as usize).wrapping_sub(1)).ok_or("no such effect")?;
                slot.bypassed = bypassed.unwrap_or(!slot.bypassed);
            }
            Command::FxWet { target, fx, wet } => {
                let pair = self.target_pair(target).ok_or("no such output")?;
                let slot = self.model.chains[pair].get_mut((fx as usize).wrapping_sub(1)).ok_or("no such effect")?;
                slot.wet = Some(wet.clamp(0.0, 1.0));
            }
            Command::LoadChain { output, name } => {
                self.target_pair(Target::Output(output)).ok_or("no such output")?;
                return self.handle(&format!("chain {output} {name}")).map(|_| ());
            }
            Command::Scene { name } => return self.handle(&format!("scene {name}")).map(|_| ()),
            // Not on Linux (yet): pan, solo, names, plugin parameters and presets, windows, safety mute.
            _ => return Err("not available on Linux".into()),
        }
        self.changed();
        Ok(())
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
        control::State { tracks: outputs.clone(), outputs, chain_bypassed: self.model.chain_bypassed.clone(), safety_muted: false }
    }
}

/// The OSC thread: listens while the settings say so (opened anew when they change), runs
/// commands and sends feedback for what changed, ten times a second.
pub(super) fn start(service: Arc<Mutex<Service>>, quit: Arc<AtomicBool>) {
    std::thread::Builder::new()
        .name("masterchain-osc".into())
        .spawn(move || {
            let mut current: Option<OscSettings> = None;
            let mut socket: Option<UdpSocket> = None;
            let mut config = Config::default_config();
            let mut sender: Option<SocketAddr> = None;
            let mut last: Option<control::State> = None;
            let mut last_feedback = Instant::now();
            let mut buffer = [0u8; 65536];
            while !quit.load(Ordering::SeqCst) {
                let settings = service.lock().unwrap().remote.osc.clone();
                if current.as_ref() != Some(&settings) {
                    socket = None;
                    last = None;
                    sender = None;
                    if settings.enabled {
                        config = settings.config();
                        match UdpSocket::bind(("0.0.0.0", settings.port)) {
                            Ok(s) => {
                                let _ = s.set_read_timeout(Some(Duration::from_millis(50)));
                                socket = Some(s);
                            }
                            Err(e) => service.lock().unwrap().remote_error(format!("OSC couldn't listen on port {}: {e}", settings.port)),
                        }
                    }
                    current = Some(settings.clone());
                }
                let Some(sock) = &socket else {
                    std::thread::sleep(Duration::from_millis(200));
                    continue;
                };
                if let Ok((n, from)) = sock.recv_from(&mut buffer) {
                    sender = Some(SocketAddr::new(from.ip(), settings.feedback_port));
                    let commands: Vec<Command> = osc::decode(&buffer[..n]).iter().filter_map(|m| control::command(&config, m)).collect();
                    if !commands.is_empty() {
                        let mut s = service.lock().unwrap();
                        for command in commands {
                            let _ = s.remote_command(command);
                        }
                    }
                }
                if last_feedback.elapsed() >= Duration::from_millis(100) {
                    last_feedback = Instant::now();
                    let to = if settings.feedback_host.is_empty() {
                        sender
                    } else {
                        (settings.feedback_host.as_str(), settings.feedback_port).to_socket_addrs().ok().and_then(|mut a| a.next())
                    };
                    if let Some(to) = to {
                        let state = service.lock().unwrap().remote_state();
                        let messages = control::feedback(&config, last.as_ref(), &state);
                        for chunk in messages.chunks(32) {
                            let _ = sock.send_to(&osc::encode_bundle(chunk), to);
                        }
                        last = Some(state);
                    }
                }
            }
        })
        .expect("OSC thread");
}
