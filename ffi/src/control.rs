//! Remote control for the app (see `masterchain_core::control`): OSC over UDP (a thread of its
//! own receives; commands go to the app as JSON through a callback), MIDI as bytes the app passes
//! in and sends out (it owns the MIDI ports), learned MIDI controls, and feedback from the app's
//! state.

use crate::guarded;
use masterchain_core::control::{self, MidiBinding, State};
use masterchain_core::json;
use masterchain_core::osc::{self, Config};
use std::ffi::{c_char, c_void, CStr, CString};
use std::net::{SocketAddr, ToSocketAddrs, UdpSocket};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

/// Called with a command as JSON (`masterchain_core::control::Command`), on the OSC thread.
pub type McCommandCallback = extern "C" fn(context: *mut c_void, command: *const c_char);

struct Shared {
    config: Config,
    bindings: Vec<MidiBinding>,
    /// The address the next MIDI control is learned onto.
    learning: Option<String>,
    last: Option<State>,
}

struct Osc {
    socket: UdpSocket,
    send_to: Option<SocketAddr>,
    /// Where the last message came from (feedback goes there when no target is set).
    last_sender: Arc<Mutex<Option<SocketAddr>>>,
    running: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

pub struct McControl {
    shared: Arc<Mutex<Shared>>,
    osc: Option<Osc>,
}

fn returned(text: String) -> *mut c_char {
    CString::new(text.replace('\0', "")).map_or(std::ptr::null_mut(), |c| c.into_raw())
}

unsafe fn text_of(text: *const c_char) -> Option<String> {
    (!text.is_null()).then(|| CStr::from_ptr(text).to_string_lossy().into_owned())
}

/// A remote control with a pattern config (`.ReaperOSC` text; null: MasterChain's default; a
/// user's config gets MasterChain's own actions added). Free with `mc_control_free`.
///
/// # Safety
/// `config`: a NUL-terminated string or null.
#[no_mangle]
pub unsafe extern "C" fn mc_control_new(config: *const c_char) -> *mut McControl {
    guarded(std::ptr::null_mut(), || {
        let config = text_of(config).map_or_else(Config::default_config, |t| Config::parse(&t).with_masterchain_actions());
        let shared = Shared { config, bindings: Vec::new(), learning: None, last: None };
        Box::into_raw(Box::new(McControl { shared: Arc::new(Mutex::new(shared)), osc: None }))
    })
}

/// # Safety
/// `control` from `mc_control_new` (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_control_free(control: *mut McControl) {
    guarded((), || {
        if !control.is_null() {
            let mut control = Box::from_raw(control);
            stop(&mut control);
        }
    })
}

fn stop(control: &mut McControl) {
    if let Some(mut osc) = control.osc.take() {
        osc.running.store(false, Ordering::Relaxed);
        if let Some(thread) = osc.thread.take() {
            let _ = thread.join();
        }
    }
}

/// Listens for OSC on `port` (all interfaces) and sends feedback to `host`:`send_port` (host
/// null or empty: back to whoever sent last). Commands arrive through `callback` on the OSC
/// thread. False if the port can't be opened.
///
/// # Safety
/// `control` from `mc_control_new`; `host` NUL-terminated or null; `callback` callable from any
/// thread with `context` until `mc_control_osc_stop` or `mc_control_free` returns.
#[no_mangle]
pub unsafe extern "C" fn mc_control_osc_start(
    control: *mut McControl,
    port: u16,
    host: *const c_char,
    send_port: u16,
    callback: McCommandCallback,
    context: *mut c_void,
) -> bool {
    guarded(false, || {
        let Some(control) = control.as_mut() else { return false };
        stop(control);
        let Ok(socket) = UdpSocket::bind(("0.0.0.0", port)) else { return false };
        let _ = socket.set_read_timeout(Some(Duration::from_millis(200)));
        let send_to = text_of(host)
            .filter(|h| !h.trim().is_empty())
            .and_then(|h| (h.trim(), send_port).to_socket_addrs().ok()?.next());
        let Ok(receiver) = socket.try_clone() else { return false };
        let running = Arc::new(AtomicBool::new(true));
        let last_sender = Arc::new(Mutex::new(None));
        let shared = control.shared.clone();
        let context = context as usize;
        let thread = {
            let running = running.clone();
            let last_sender = last_sender.clone();
            std::thread::Builder::new()
                .name("MasterChain OSC".into())
                .spawn(move || {
                    let mut buffer = vec![0u8; 65536];
                    while running.load(Ordering::Relaxed) {
                        let Ok((n, from)) = receiver.recv_from(&mut buffer) else { continue };
                        *last_sender.lock().unwrap() = Some(SocketAddr::new(from.ip(), if send_port != 0 { send_port } else { from.port() }));
                        let commands: Vec<String> = {
                            let shared = shared.lock().unwrap();
                            osc::decode(&buffer[..n])
                                .iter()
                                .filter_map(|m| control::command(&shared.config, m))
                                .filter_map(|c| json::to_string(&c).ok())
                                .collect()
                        };
                        for command in commands {
                            if let Ok(text) = CString::new(command) {
                                callback(context as *mut c_void, text.as_ptr());
                            }
                        }
                    }
                })
                .ok()
        };
        control.osc = Some(Osc { socket, send_to, last_sender, running, thread });
        // a new connection: everything sent again
        control.shared.lock().unwrap().last = None;
        true
    })
}

/// Stops listening for OSC.
///
/// # Safety
/// `control` from `mc_control_new` (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_control_osc_stop(control: *mut McControl) {
    guarded((), || {
        if let Some(control) = control.as_mut() {
            stop(control);
        }
    })
}

/// The app's state (JSON as `masterchain_core::control::State`): what changed since the last
/// call goes out as OSC feedback (if OSC runs), and comes back as MIDI feedback for the learned
/// controls – one message per line as hex bytes ("B0 07 40"), to be freed with `mc_string_free`.
/// `all`: everything again (a controller connected).
///
/// # Safety
/// `control` from `mc_control_new`; `state` NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn mc_control_feedback(control: *mut McControl, state: *const c_char, all: bool) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(control) = control.as_mut() else { return std::ptr::null_mut() };
        let Some(state) = text_of(state).and_then(|t| json::from_str::<State>(&t).ok()) else { return std::ptr::null_mut() };
        let (messages, midi) = {
            let mut shared = control.shared.lock().unwrap();
            let old = if all { None } else { shared.last.take() };
            let messages = control::feedback(&shared.config, old.as_ref(), &state);
            let midi = control::midi_feedback(&shared.bindings, &messages);
            shared.last = Some(state);
            (messages, midi)
        };
        if let Some(osc) = &control.osc {
            let target = osc.send_to.or(*osc.last_sender.lock().unwrap());
            if let Some(target) = target {
                // in bundles of a size every network takes
                let mut batch = Vec::new();
                let mut size = 0;
                for m in messages {
                    let len = osc::encode(&m).len() + 4;
                    if size + len > 1200 && !batch.is_empty() {
                        let _ = osc.socket.send_to(&osc::encode_bundle(&batch), target);
                        batch.clear();
                        size = 0;
                    }
                    size += len;
                    batch.push(m);
                }
                if !batch.is_empty() {
                    let _ = osc.socket.send_to(&osc::encode_bundle(&batch), target);
                }
            }
        }
        let lines: Vec<String> = midi.iter().map(|m| m.iter().map(|b| format!("{b:02X}")).collect::<Vec<_>>().join(" ")).collect();
        returned(lines.join("\n"))
    })
}

/// A MIDI message from a controller: the command it gives (JSON), or null. While learning
/// (`mc_control_learn`), the control is bound instead and `{"learned": "<address>"}` returned.
///
/// # Safety
/// `control` from `mc_control_new`; `bytes` valid for `length` bytes.
#[no_mangle]
pub unsafe extern "C" fn mc_control_midi_in(control: *mut McControl, bytes: *const u8, length: usize) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(control) = control.as_mut() else { return std::ptr::null_mut() };
        if bytes.is_null() || length == 0 {
            return std::ptr::null_mut();
        }
        let bytes = std::slice::from_raw_parts(bytes, length);
        let mut shared = control.shared.lock().unwrap();
        if let Some(address) = shared.learning.clone() {
            // a control moved (not a note released): learned
            if let Some((midi, value)) = control::midi_control(bytes) {
                let is_release = matches!(midi, control::MidiControl::Note { .. }) && value == 0.0;
                if !is_release {
                    control::learn(&mut shared.bindings, midi, &address);
                    shared.learning = None;
                    return returned(format!("{{\"learned\": \"{address}\"}}"));
                }
            }
            return std::ptr::null_mut();
        }
        let Some(message) = control::midi_message(&shared.bindings, bytes) else { return std::ptr::null_mut() };
        control::command(&shared.config, &message)
            .and_then(|c| json::to_string(&c).ok())
            .map_or(std::ptr::null_mut(), returned)
    })
}

/// The next MIDI control moved is learned onto `address` (an OSC address, e.g.
/// "/track/1/volume"); null cancels learning.
///
/// # Safety
/// `control` from `mc_control_new`; `address` NUL-terminated or null.
#[no_mangle]
pub unsafe extern "C" fn mc_control_learn(control: *mut McControl, address: *const c_char) {
    guarded((), || {
        if let Some(control) = control.as_mut() {
            control.shared.lock().unwrap().learning = text_of(address).filter(|a| a.starts_with('/'));
        }
    })
}

/// The learned MIDI controls as their file's text (to be freed with `mc_string_free`).
///
/// # Safety
/// `control` from `mc_control_new`.
#[no_mangle]
pub unsafe extern "C" fn mc_control_bindings(control: *mut McControl) -> *mut c_char {
    guarded(std::ptr::null_mut(), || match control.as_ref() {
        Some(control) => returned(control::write_bindings(&control.shared.lock().unwrap().bindings)),
        None => std::ptr::null_mut(),
    })
}

/// The learned MIDI controls for showing them: JSON `[{"title": "CC 7 (channel 1)", "address": …}]`.
///
/// # Safety
/// `control` from `mc_control_new`.
#[no_mangle]
pub unsafe extern "C" fn mc_control_learned(control: *mut McControl) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(control) = control.as_ref() else { return std::ptr::null_mut() };
        let list = control::learned(&control.shared.lock().unwrap().bindings);
        json::to_string(&list).map_or(std::ptr::null_mut(), returned)
    })
}

/// Forgets a learned MIDI control (its place in `mc_control_learned`'s list).
///
/// # Safety
/// `control` from `mc_control_new`.
#[no_mangle]
pub unsafe extern "C" fn mc_control_forget(control: *mut McControl, index: usize) {
    guarded((), || {
        if let Some(control) = control.as_mut() {
            let mut shared = control.shared.lock().unwrap();
            if index < shared.bindings.len() {
                shared.bindings.remove(index);
            }
        }
    })
}

/// Sets the learned MIDI controls from their file's text.
///
/// # Safety
/// `control` from `mc_control_new`; `text` NUL-terminated or null.
#[no_mangle]
pub unsafe extern "C" fn mc_control_set_bindings(control: *mut McControl, text: *const c_char) {
    guarded((), || {
        if let Some(control) = control.as_mut() {
            control.shared.lock().unwrap().bindings = control::read_bindings(&text_of(text).unwrap_or_default());
        }
    })
}

/// The mixer's tracks (JSON as `MasterChainScene.Mixer`) in the order OSC and MIDI number them:
/// JSON `[{"mix": id, "source": id?}]`.
///
/// # Safety
/// `mixer`: NUL-terminated or null.
#[no_mangle]
pub unsafe extern "C" fn mc_control_tracks(mixer: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(mixer) = text_of(mixer).and_then(|t| json::from_str::<masterchain_core::reaper::Mixer>(&t).ok()) else {
            return std::ptr::null_mut();
        };
        json::to_string(&control::tracks(&mixer)).map_or(std::ptr::null_mut(), returned)
    })
}

/// A CSON file's text changed to hold the values of a JSON text: comments and layout stay, only
/// what differs changes (an original that isn't CSON: written anew).
///
/// # Safety
/// `original`, `json`: NUL-terminated or null.
#[no_mangle]
pub unsafe extern "C" fn mc_cson_update(original: *const c_char, json: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(text) = text_of(json) else { return std::ptr::null_mut() };
        json::cson_update_from_text(&text_of(original).unwrap_or_default(), &text).map_or(std::ptr::null_mut(), returned)
    })
}

/// A CSON (or JSON) file's text as JSON, for the macOS app's decoders.
///
/// # Safety
/// `text`: NUL-terminated or null.
#[no_mangle]
pub unsafe extern "C" fn mc_cson_to_json(text: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        text_of(text).and_then(|t| json::json_from_text(&t).ok()).map_or(std::ptr::null_mut(), returned)
    })
}

/// MasterChain's default OSC pattern config (`.ReaperOSC` text), e.g. to save as a starting
/// point for one's own.
#[no_mangle]
pub extern "C" fn mc_control_default_config() -> *mut c_char {
    guarded(std::ptr::null_mut(), || returned(osc::DEFAULT_CONFIG.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    fn take(p: *mut c_char) -> Option<String> {
        if p.is_null() {
            return None;
        }
        let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_string();
        unsafe { crate::mc_string_free(p) };
        Some(s)
    }

    static SENDER: Mutex<Option<mpsc::Sender<String>>> = Mutex::new(None);

    extern "C" fn received(_: *mut c_void, command: *const c_char) {
        let text = unsafe { CStr::from_ptr(command) }.to_string_lossy().into_owned();
        if let Some(tx) = SENDER.lock().unwrap().as_ref() {
            let _ = tx.send(text);
        }
    }

    #[test]
    fn osc_over_udp_both_ways() {
        let (tx, rx) = mpsc::channel();
        *SENDER.lock().unwrap() = Some(tx);
        let device = UdpSocket::bind("127.0.0.1:0").unwrap();
        device.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
        let device_port = device.local_addr().unwrap().port();
        let control = unsafe { mc_control_new(std::ptr::null()) };
        // a free port for MasterChain
        let port = UdpSocket::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let host = CString::new("127.0.0.1").unwrap();
        assert!(unsafe { mc_control_osc_start(control, port, host.as_ptr(), device_port, received, std::ptr::null_mut()) });
        // the device moves a fader
        let message = osc::Message::new("/track/2/mute", vec![osc::Arg::Int(1)]);
        device.send_to(&osc::encode(&message), ("127.0.0.1", port)).unwrap();
        let command = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert!(command.contains("\"mute\"") && command.contains("\"track\": 2"), "{command}");
        // feedback to the device
        let state = CString::new(r#"{"tracks":[{"name":"Stream","position":0.5}],"outputs":[]}"#).unwrap();
        take(unsafe { mc_control_feedback(control, state.as_ptr(), true) });
        let mut buffer = [0u8; 4096];
        let (n, _) = device.recv_from(&mut buffer).unwrap();
        let got = osc::decode(&buffer[..n]);
        assert!(got.iter().any(|m| m.address == "/track/1/name"), "{got:?}");
        unsafe { mc_control_free(control) };
    }

    #[test]
    fn midi_learn_and_feedback() {
        let control = unsafe { mc_control_new(std::ptr::null()) };
        let address = CString::new("/track/1/volume").unwrap();
        unsafe { mc_control_learn(control, address.as_ptr()) };
        let learned = take(unsafe { mc_control_midi_in(control, [0xb0u8, 7, 10].as_ptr(), 3) }).unwrap();
        assert!(learned.contains("/track/1/volume"));
        let command = take(unsafe { mc_control_midi_in(control, [0xb0u8, 7, 127].as_ptr(), 3) }).unwrap();
        assert!(command.contains("\"volume\"") && command.contains("\"position\": 1"), "{command}");
        let state = CString::new(r#"{"tracks":[{"name":"A","position":0.5}]}"#).unwrap();
        let midi = take(unsafe { mc_control_feedback(control, state.as_ptr(), true) }).unwrap();
        assert_eq!(midi, "B0 07 40");
        let text = take(unsafe { mc_control_bindings(control) }).unwrap();
        assert!(text.contains("address: \"/track/1/volume\""), "{text}");
        let learned = take(unsafe { mc_control_learned(control) }).unwrap();
        assert!(learned.contains("CC 7 (channel 1)"), "{learned}");
        unsafe { mc_control_forget(control, 0) };
        assert_eq!(take(unsafe { mc_control_learned(control) }).unwrap().trim(), "[]");
        unsafe { mc_control_set_bindings(control, std::ptr::null()) };
        assert!(take(unsafe { mc_control_midi_in(control, [0xb0u8, 7, 127].as_ptr(), 3) }).is_none());
        assert!(take(mc_control_default_config()).unwrap().contains("TRACK_VOLUME"));
        // CSON for the app's files
        let cson = take(unsafe { mc_cson_update(std::ptr::null(), c"{\"name\": \"Live\", \"routes\": [1, 2]}".as_ptr()) }).unwrap();
        assert!(cson.starts_with("name: \"Live\""), "{cson}");
        let json_again = CString::new(cson).unwrap();
        let back = take(unsafe { mc_cson_to_json(json_again.as_ptr()) }).unwrap();
        assert!(back.contains("\"routes\""), "{back}");
        // comments kept when written again
        let commented = CString::new(format!("# mine\n{}", json_again.to_str().unwrap())).unwrap();
        let again = take(unsafe { mc_cson_update(commented.as_ptr(), c"{\"name\": \"Stage\"}".as_ptr()) }).unwrap();
        assert!(again.contains("# mine") && again.contains("Stage") && !again.contains("routes"), "{again}");
        unsafe { mc_control_free(control) };
    }
}
