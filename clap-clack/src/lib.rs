//! CLAP effects on clack-host – a test alternative to `masterchain-clap` (on `clap-sys`) with the
//! same API, so the app and the C interface switch with one line in their `Cargo.toml`.
//!
//! A [`Clap`] finds the installed effects and loads them. A [`Plugin`] is made on the CLAP main
//! thread (`main_thread`) and then shared with the audio thread: parameter changes go through
//! atomics and reach the plugin as events at the start of the next block; changes the plugin
//! makes itself come back the same way. Its whole state can be saved and restored, its latency
//! read. Not here (yet): the plugins' own windows, timers and file descriptors (Linux).

use clack_extensions::audio_ports::{AudioPortInfoBuffer, PluginAudioPorts};
use clack_extensions::latency::PluginLatency;
use clack_extensions::params::{ParamInfoBuffer, ParamInfoFlags, PluginParams};
use clack_extensions::state::PluginState;
use clack_host::events::event_types::ParamValueEvent;
use clack_host::prelude::*;
use std::cell::{Cell, RefCell, UnsafeCell};
use std::collections::HashMap;
use std::ffi::CString;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

mod main_thread;
use main_thread::{run, Send_};

/// A plugin as listed in the browser.
#[derive(Clone, Debug, PartialEq)]
pub struct Description {
    pub id: String,
    pub name: String,
    pub vendor: String,
    pub path: PathBuf,
    /// CLAP features, e.g. "audio-effect", "reverb", "equalizer".
    pub features: Vec<String>,
}

/// A parameter.
#[derive(Clone, Debug, PartialEq)]
pub struct Param {
    pub id: u32,
    pub name: String,
    pub module: String,
    pub min: f64,
    pub max: f64,
    pub default: f64,
    pub stepped: bool,
    /// Names of the values of a stepped parameter with few values.
    pub choices: Vec<String>,
}

// --- Finding plugins ---------------------------------------------------------------------

/// Folders of the user's choice, looked in after the usual ones.
static EXTRA_PATHS: Mutex<Vec<PathBuf>> = Mutex::new(Vec::new());

/// Sets the folders looked in besides the usual ones (the next search uses them).
pub fn set_extra_paths(paths: Vec<PathBuf>) {
    *EXTRA_PATHS.lock().unwrap() = paths;
}

/// Where CLAP plugins are looked for: `$CLAP_PATH`, the platform's usual folders, the extra ones.
pub fn search_paths() -> Vec<PathBuf> {
    let mut paths: Vec<PathBuf> = std::env::var_os("CLAP_PATH").map(|p| std::env::split_paths(&p).collect()).unwrap_or_default();
    let home = std::env::var_os("HOME").map(PathBuf::from);
    if cfg!(target_os = "macos") {
        if let Some(home) = home {
            paths.push(home.join("Library/Audio/Plug-Ins/CLAP"));
        }
        paths.push("/Library/Audio/Plug-Ins/CLAP".into());
    } else {
        if let Some(home) = home {
            paths.push(home.join(".clap"));
        }
        paths.push("/usr/lib/clap".into());
        paths.push("/usr/local/lib/clap".into());
    }
    for extra in EXTRA_PATHS.lock().unwrap().iter() {
        if !paths.contains(extra) {
            paths.push(extra.clone());
        }
    }
    paths
}

fn clap_files(dir: &Path, depth: usize, out: &mut Vec<PathBuf>) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        // A file (Linux, Windows) or a bundle (macOS) – not looked into.
        if path.extension().is_some_and(|e| e == "clap") && (path.is_file() || path.join("Contents").is_dir()) {
            out.push(path);
        } else if path.is_dir() && depth < 4 {
            clap_files(&path, depth + 1, out);
        }
    }
}

/// The main thread's state: loaded entries, what was found, the running instances.
#[derive(Default)]
struct Registry {
    entries: HashMap<PathBuf, PluginEntry>,
    found: Option<Vec<Description>>,
    instances: HashMap<u64, Vec<PluginInstance<Host>>>,
    /// The instances' callback flags (same keys).
    callbacks: HashMap<u64, Vec<Arc<AtomicBool>>>,
}

thread_local! {
    /// Main thread only.
    static REGISTRY: RefCell<Registry> = RefCell::new(Registry::default());
}

/// Main thread.
fn entry(path: &Path) -> Result<PluginEntry, String> {
    if let Some(entry) = REGISTRY.with(|r| r.borrow().entries.get(path).cloned()) {
        return Ok(entry);
    }
    // SAFETY: loading a plugin library runs its code; that is what a host does.
    let entry = unsafe { PluginEntry::load(path) }.map_err(|e| format!("{e:?}"))?;
    REGISTRY.with(|r| r.borrow_mut().entries.insert(path.to_path_buf(), entry.clone()));
    Ok(entry)
}

fn text(c: Option<&std::ffi::CStr>) -> String {
    c.map(|c| c.to_string_lossy().into_owned()).unwrap_or_default()
}

/// Main thread.
fn effects() -> Vec<Description> {
    if let Some(found) = REGISTRY.with(|r| r.borrow().found.clone()) {
        return found;
    }
    let mut files = Vec::new();
    for dir in search_paths() {
        clap_files(&dir, 0, &mut files);
    }
    files.sort();
    files.dedup();
    let mut found = Vec::new();
    for file in files {
        let Ok(entry) = entry(&file) else { continue };
        let Some(factory) = entry.get_plugin_factory() else { continue };
        for d in factory.plugin_descriptors() {
            let features = d.features().map(|f| f.to_string_lossy().into_owned()).collect();
            found.push(Description { id: text(d.id()), name: text(d.name()), vendor: text(d.vendor()), path: file.clone(), features });
        }
    }
    found.retain(|d| d.features.iter().any(|f| f == "audio-effect"));
    found.sort_by_key(|d| d.name.to_lowercase());
    REGISTRY.with(|r| r.borrow_mut().found = Some(found.clone()));
    found
}

/// The installed CLAP plugins. (The libraries live on the CLAP main thread.)
#[derive(Default)]
pub struct Clap;

impl Clap {
    pub fn new() -> Self {
        Self
    }

    /// All installed effects (read once; [`Clap::rescan`] reads again).
    pub fn effects(&mut self) -> Vec<Description> {
        run(effects)
    }

    pub fn rescan(&mut self) {
        run(|| REGISTRY.with(|r| r.borrow_mut().found = None));
    }

    /// Loads a plugin by its ID, with saved parameter values or a whole saved state.
    pub fn instantiate(&mut self, id: &str, sample_rate: f64, block_size: usize, values: &[(u32, f64)], state: Option<&[u8]>) -> Result<Plugin, String> {
        let (id, values, state) = (id.to_string(), values.to_vec(), state.map(<[u8]>::to_vec));
        run(move || Plugin::new(&id, sample_rate, block_size.max(16), &values, state.as_deref()))
    }
}

// --- Host side --------------------------------------------------------------------------

/// What a plugin instance can ask of us.
pub(crate) struct Shared {
    callback: Arc<AtomicBool>,
}

impl<'a> SharedHandler<'a> for Shared {
    fn request_restart(&self) {}
    fn request_process(&self) {}
    fn request_callback(&self) {
        self.callback.store(true, Ordering::Release);
        main_thread::wake();
    }
}

pub(crate) struct Host;

impl HostHandlers for Host {
    type Shared<'a> = Shared;
    type MainThread<'a> = ();
    type AudioProcessor<'a> = ();
}

/// Main thread: the instances that asked for a callback get it.
pub(crate) fn answer_callbacks() {
    REGISTRY.with(|r| {
        let mut r = r.borrow_mut();
        let r = &mut *r;
        for (key, flags) in &r.callbacks {
            let Some(instances) = r.instances.get_mut(key) else { continue };
            for (instance, flag) in instances.iter_mut().zip(flags) {
                if flag.swap(false, Ordering::AcqRel) {
                    instance.call_on_main_thread_callback();
                }
            }
        }
    });
}

static NEXT_KEY: AtomicU64 = AtomicU64::new(1);

// --- A running plugin -------------------------------------------------------------------

/// The audio side of one instance: its processor and buffers (made on the main thread).
struct Audio {
    processor: Option<PluginAudioProcessor<Host>>,
    /// Per port (main first; the others get silence / are discarded), per channel.
    inputs: Vec<Vec<Vec<f32>>>,
    outputs: Vec<Vec<Vec<f32>>>,
    in_ports: AudioPorts,
    out_ports: AudioPorts,
}

pub struct Plugin {
    key: u64,
    pub id: String,
    pub name: String,
    pub sample_rate: f64,
    block_size: usize,
    pub params: Vec<Param>,
    values: Box<[AtomicU64]>,
    /// Values set from outside, waiting for the next block.
    pending: Box<[AtomicBool]>,
    /// One stereo instance, or two for a mono plugin (audio thread only).
    audio: UnsafeCell<Vec<Audio>>,
    events: UnsafeCell<(EventBuffer, EventBuffer)>,
    steady_time: Cell<u64>,
}

// Used by one thread at a time for processing (the audio thread); everything else is atomics
// or goes through the main thread.
unsafe impl Send for Plugin {}
unsafe impl Sync for Plugin {}

impl Plugin {
    /// Main thread.
    fn new(id: &str, sample_rate: f64, block_size: usize, values: &[(u32, f64)], state: Option<&[u8]>) -> Result<Self, String> {
        let description = effects().into_iter().find(|d| d.id == id).ok_or_else(|| format!("The CLAP plugin {id} isn't installed."))?;
        let entry = entry(&description.path)?;
        let plugin_id = CString::new(id).map_err(|e| e.to_string())?;
        let host_info = HostInfo::new("MasterChain", "MasterChain", "", "0.1").map_err(|e| e.to_string())?;
        let key = NEXT_KEY.fetch_add(1, Ordering::Relaxed);

        let make = |flag: Arc<AtomicBool>| -> Result<PluginInstance<Host>, String> {
            PluginInstance::<Host>::new(|_| Shared { callback: flag }, |_| (), &entry, &plugin_id, &host_info)
                .map_err(|e| format!("{} couldn't be started ({e:?}).", description.name))
        };
        let ports = |instance: &mut PluginInstance<Host>, input: bool| -> Vec<u32> {
            let handle = instance.plugin_handle();
            let Some(ext) = handle.get_extension::<PluginAudioPorts>() else { return vec![2] };
            let mut buffer = AudioPortInfoBuffer::new();
            (0..ext.count(&handle, input)).map(|i| ext.get(&handle, i, input, &mut buffer).map_or(2, |p| p.channel_count)).collect()
        };

        let first_flag = Arc::new(AtomicBool::new(false));
        let mut first = make(first_flag.clone())?;
        let (input_ports, output_ports) = (ports(&mut first, true), ports(&mut first, false));
        let (inputs, outputs) = (input_ports.first().copied().unwrap_or(0), output_ports.first().copied().unwrap_or(0));
        if inputs == 0 || outputs == 0 {
            return Err(format!("{} isn't an effect (no audio in and out).", description.name));
        }
        let mut instances = vec![(first, first_flag)];
        if inputs == 1 && outputs == 1 {
            let flag = Arc::new(AtomicBool::new(false));
            instances.push((make(flag.clone())?, flag)); // mono: one per channel
        }

        // Its state, then the parameters as they are now.
        for (instance, _) in instances.iter_mut() {
            if let Some(state) = state {
                let handle = instance.plugin_handle();
                if let Some(ext) = handle.get_extension::<PluginState>() {
                    let _ = ext.load(&handle, &mut std::io::Cursor::new(state));
                }
            }
        }
        let mut params = Vec::new();
        {
            let instance = &mut instances[0].0;
            let handle = instance.plugin_handle();
            if let Some(ext) = handle.get_extension::<PluginParams>() {
                let mut buffer = ParamInfoBuffer::new();
                for i in 0..ext.count(&handle) {
                    let Some(info) = ext.get_info(&handle, i, &mut buffer) else { continue };
                    let (id, name, module) = (info.id, String::from_utf8_lossy(info.name).into_owned(), String::from_utf8_lossy(info.module).into_owned());
                    let (min, max, default) = (info.min_value, info.max_value, info.default_value);
                    let stepped = info.flags.contains(ParamInfoFlags::IS_STEPPED);
                    if info.flags.contains(ParamInfoFlags::IS_HIDDEN) || info.flags.contains(ParamInfoFlags::IS_READONLY) {
                        continue;
                    }
                    // Names of the values of a stepped parameter with few values.
                    let mut choices = Vec::new();
                    if stepped && max - min <= 32.0 {
                        let mut text = [0u8; 256];
                        for v in (min.round() as i64)..=(max.round() as i64) {
                            match ext.value_to_text(&handle, id, v as f64, &mut text) {
                                Ok(t) => choices.push(String::from_utf8_lossy(t.split(|b| *b == 0).next().unwrap_or(&[])).into_owned()),
                                Err(_) => {
                                    choices.clear();
                                    break;
                                }
                            }
                        }
                    }
                    params.push(Param { id: id.get(), name, module, min, max, default, stepped, choices });
                }
            }
        }
        let current: Vec<f64> = {
            let instance = &mut instances[0].0;
            let handle = instance.plugin_handle();
            let ext = handle.get_extension::<PluginParams>();
            params.iter().map(|p| ext.as_ref().and_then(|e| e.get_value(&handle, ClapId::new(p.id))).unwrap_or(p.default)).collect()
        };
        let atomics: Box<[AtomicU64]> = current.iter().map(|v| AtomicU64::new(v.to_bits())).collect();
        let pending: Box<[AtomicBool]> = params.iter().map(|_| AtomicBool::new(false)).collect();

        // Activated: the audio processors and their buffers.
        let configuration = PluginAudioConfiguration { sample_rate, min_frames_count: 1, max_frames_count: block_size as u32 };
        let mut audio = Vec::new();
        let mut kept = Vec::new();
        let mut flags = Vec::new();
        for (mut instance, flag) in instances {
            let stopped = instance.activate(|_, _| (), configuration).map_err(|e| format!("{} couldn't be activated ({e:?}).", description.name))?;
            let buffers = |ports: &[u32]| -> Vec<Vec<Vec<f32>>> { ports.iter().map(|&c| (0..c).map(|_| vec![0.0; block_size]).collect()).collect() };
            audio.push(Audio {
                processor: Some(stopped.into()),
                inputs: buffers(&input_ports),
                outputs: buffers(&output_ports),
                in_ports: AudioPorts::with_capacity(input_ports.iter().sum::<u32>() as usize, input_ports.len()),
                out_ports: AudioPorts::with_capacity(output_ports.iter().sum::<u32>() as usize, output_ports.len()),
            });
            kept.push(instance);
            flags.push(flag);
        }
        REGISTRY.with(|r| {
            let mut r = r.borrow_mut();
            r.instances.insert(key, kept);
            r.callbacks.insert(key, flags);
        });
        let plugin = Plugin {
            key,
            id: id.to_string(),
            name: description.name.clone(),
            sample_rate,
            block_size,
            params,
            values: atomics,
            pending,
            audio: UnsafeCell::new(audio),
            events: UnsafeCell::new((EventBuffer::with_capacity(512), EventBuffer::with_capacity(512))),
            steady_time: Cell::new(0),
        };
        // Saved values (without a state) go to the plugin with the first block.
        if state.is_none() {
            for &(id, value) in values {
                plugin.set(id, value);
            }
        }
        Ok(plugin)
    }

    /// Any thread: sets a parameter; takes effect at the next block.
    pub fn set(&self, id: u32, value: f64) {
        if let Some(i) = self.params.iter().position(|p| p.id == id) {
            self.values[i].store(value.to_bits(), Ordering::Relaxed);
            self.pending[i].store(true, Ordering::Release);
        }
    }

    pub fn value(&self, id: u32) -> Option<f64> {
        let i = self.params.iter().position(|p| p.id == id)?;
        Some(f64::from_bits(self.values[i].load(Ordering::Relaxed)))
    }

    /// All parameters with their current values.
    pub fn values(&self) -> Vec<(u32, f64)> {
        self.params.iter().zip(self.values.iter()).map(|(p, v)| (p.id, f64::from_bits(v.load(Ordering::Relaxed)))).collect()
    }

    /// The plugin's whole state, to save with the slot.
    pub fn save_state(&self) -> Option<Vec<u8>> {
        let key = self.key;
        run(move || {
            REGISTRY.with(|r| {
                let mut r = r.borrow_mut();
                let instance = r.instances.get_mut(&key)?.first_mut()?;
                let handle = instance.plugin_handle();
                let ext = handle.get_extension::<PluginState>()?;
                let mut data = Vec::new();
                ext.save(&handle, &mut data).ok().map(|_| data)
            })
        })
    }

    /// The plugin's latency in frames (0 without).
    pub fn latency(&self) -> u32 {
        let key = self.key;
        run(move || {
            REGISTRY.with(|r| {
                let mut r = r.borrow_mut();
                let Some(instance) = r.instances.get_mut(&key).and_then(|i| i.first_mut()) else { return 0 };
                let handle = instance.plugin_handle();
                handle.get_extension::<PluginLatency>().map_or(0, |ext| ext.get(&handle))
            })
        })
    }

    /// Plugin windows: not in this variant.
    pub fn has_gui(&self) -> bool {
        false
    }

    pub fn open_gui(&self, _title: &str) -> Result<(), String> {
        Err("Plugin windows aren't supported by the clack-host variant.".into())
    }

    pub fn close_gui(&self) {}

    pub fn gui_open(&self) -> bool {
        false
    }

    /// macOS: plugin windows aren't in this variant yet (the same API as masterchain-clap).
    #[cfg(target_os = "macos")]
    pub fn open_gui_in(&self, _parent: *mut std::ffi::c_void) -> Result<(u32, u32), String> {
        Err("Plugin windows aren't supported by the clack-host variant.".into())
    }

    #[cfg(target_os = "macos")]
    pub fn gui_can_resize(&self) -> bool {
        false
    }

    #[cfg(target_os = "macos")]
    pub fn set_gui_size(&self, _width: u32, _height: u32) -> Option<(u32, u32)> {
        None
    }

    #[cfg(target_os = "macos")]
    pub fn take_gui_resize_request(&self) -> Option<(u32, u32)> {
        None
    }

    #[cfg(target_os = "macos")]
    pub fn take_gui_closed(&self) -> bool {
        false
    }

    /// Audio thread only: processes a stereo block in place.
    pub fn process(&self, left: &mut [f32], right: &mut [f32]) {
        let frames = left.len().min(right.len());
        // SAFETY: only the audio thread processes.
        let (audio, (events_in, events_out)) = unsafe { (&mut *self.audio.get(), &mut *self.events.get()) };
        for start in (0..frames).step_by(self.block_size) {
            let end = (start + self.block_size).min(frames);
            let n = end - start;
            // Parameters set since the last block.
            events_in.clear();
            for (i, p) in self.params.iter().enumerate() {
                if self.pending[i].swap(false, Ordering::Acquire) {
                    let value = f64::from_bits(self.values[i].load(Ordering::Relaxed));
                    events_in.push(&ParamValueEvent::new(0, ClapId::new(p.id), Pckn::match_all(), value));
                }
            }
            let mono = audio.len() == 2;
            for (index, instance) in audio.iter_mut().enumerate() {
                // The main port's channels from our two (a mono plugin: one each).
                let sources: [&[f32]; 2] = if mono {
                    let channel: &[f32] = if index == 0 { &left[start..end] } else { &right[start..end] };
                    [channel, channel]
                } else {
                    [&left[start..end], &right[start..end]]
                };
                for (port, channels) in instance.inputs.iter_mut().enumerate() {
                    for (c, buffer) in channels.iter_mut().enumerate() {
                        let buffer = &mut buffer[..n];
                        if port == 0 && c < 2 {
                            buffer.copy_from_slice(sources[c]);
                        } else {
                            buffer.fill(0.0);
                        }
                    }
                }
                let Some(processor) = instance.processor.as_mut() else { continue };
                if !processor.is_started() && processor.start_processing().is_err() {
                    continue;
                }
                let Audio { inputs, outputs, in_ports, out_ports, .. } = instance;
                let input_buffers = in_ports.with_input_buffers(inputs.iter_mut().map(|channels| AudioPortBuffer {
                    latency: 0,
                    channels: AudioPortBufferType::f32_input_only(channels.iter_mut().map(|b| InputChannel::variable(&mut b[..n]))),
                }));
                let mut output_buffers = out_ports.with_output_buffers(outputs.iter_mut().map(|channels| AudioPortBuffer {
                    latency: 0,
                    channels: AudioPortBufferType::f32_output_only(channels.iter_mut().map(|b| &mut b[..n])),
                }));
                events_out.clear();
                let input_events = InputEvents::from_buffer(events_in);
                let mut output_events = OutputEvents::from_buffer(events_out);
                let Ok(started) = processor.as_started_mut() else { continue };
                let _ = started.process(&input_buffers, &mut output_buffers, &input_events, &mut output_events, Some(self.steady_time.get()), None);
                // Changes the plugin made itself.
                for event in events_out.iter() {
                    if let Some(change) = event.as_event::<ParamValueEvent>() {
                        if let Some(i) = change.param_id().and_then(|id| self.params.iter().position(|p| p.id == id.get())) {
                            self.values[i].store(change.value().to_bits(), Ordering::Relaxed);
                        }
                    }
                }
            }
            // The main output port's channels back into ours.
            if mono {
                left[start..end].copy_from_slice(&audio[0].outputs[0][0][..n]);
                right[start..end].copy_from_slice(&audio[1].outputs[0][0][..n]);
            } else if let Some(main) = audio.first().and_then(|a| a.outputs.first()) {
                left[start..end].copy_from_slice(&main[0][..n]);
                let second = if main.len() > 1 { &main[1] } else { &main[0] };
                right[start..end].copy_from_slice(&second[..n]);
            }
            self.steady_time.set(self.steady_time.get() + n as u64);
        }
    }
}

impl Drop for Plugin {
    fn drop(&mut self) {
        // Stopped, then deactivated and destroyed on the main thread, where it was made.
        let processors: Vec<_> = self.audio.get_mut().iter_mut().filter_map(|a| a.processor.take()).collect();
        let processors = Send_(processors);
        let key = self.key;
        run(move || {
            let processors = processors;
            let mut instances = REGISTRY.with(|r| {
                let mut r = r.borrow_mut();
                r.callbacks.remove(&key);
                r.instances.remove(&key).unwrap_or_default()
            });
            for (instance, processor) in instances.iter_mut().zip(processors.0) {
                // Stopped (if it was started), then deactivated.
                instance.deactivate(processor.into_stopped());
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_and_runs_installed_effects() {
        let mut clap = Clap::new();
        let effects = clap.effects();
        if effects.is_empty() {
            eprintln!("no CLAP effects installed – skipped");
            return;
        }
        for d in &effects {
            match clap.instantiate(&d.id, 48_000.0, 512, &[], None) {
                Ok(plugin) => {
                    let (mut l, mut r) = (vec![0.25f32; 1500], vec![0.25f32; 1500]);
                    plugin.process(&mut l, &mut r);
                    if let Some(param) = plugin.params.first() {
                        plugin.set(param.id, param.max);
                        plugin.process(&mut l, &mut r);
                        assert_eq!(plugin.value(param.id), Some(param.max));
                    }
                    // State round trip.
                    if let Some(state) = plugin.save_state() {
                        let again = clap.instantiate(&d.id, 48_000.0, 512, &[], Some(&state)).unwrap();
                        drop(again);
                    }
                    let _ = plugin.latency();
                }
                Err(e) => eprintln!("{}: {e}", d.name),
            }
        }
    }

    #[test]
    fn three_band_eq_gain_and_state() {
        let mut clap = Clap::new();
        let Some(eq) = clap.effects().into_iter().find(|d| d.name == "3 Band EQ") else {
            eprintln!("3 Band EQ not installed – skipped");
            return;
        };
        let plugin = clap.instantiate(&eq.id, 48_000.0, 256, &[], None).unwrap();
        let master = plugin.params.iter().find(|p| p.name == "Master").expect("Master parameter").clone();
        plugin.set(master.id, -6.0);
        let (mut l, mut r) = (vec![0.5f32; 4096], vec![0.5f32; 4096]);
        plugin.process(&mut l, &mut r);
        let (mut l, mut r) = (vec![0.5f32; 4096], vec![0.5f32; 4096]);
        plugin.process(&mut l, &mut r);
        assert!((l[4000] - 0.25).abs() < 0.03, "{}", l[4000]);
        // Its state carries the value to a new instance.
        let state = plugin.save_state().expect("state");
        let again = clap.instantiate(&eq.id, 48_000.0, 256, &[], Some(&state)).unwrap();
        assert_eq!(again.value(master.id), Some(-6.0));
        // Saved values without a state too.
        let third = clap.instantiate(&eq.id, 48_000.0, 256, &[(master.id, -6.0)], None).unwrap();
        let (mut l, mut r) = (vec![0.5f32; 4096], vec![0.5f32; 4096]);
        third.process(&mut l, &mut r);
        let (mut l, mut r) = (vec![0.5f32; 4096], vec![0.5f32; 4096]);
        third.process(&mut l, &mut r);
        assert!((l[4000] - 0.25).abs() < 0.03, "{}", l[4000]);
    }
}

