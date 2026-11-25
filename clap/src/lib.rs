//! CLAP effects: finding the installed plugins and running them as stereo effects.
//!
//! A [`Clap`] finds plugins in the usual places (`$CLAP_PATH`, `~/.clap`, `/usr/lib/clap`,
//! `/usr/local/lib/clap`) and loads them. A [`Plugin`] is made on the main thread and then
//! shared with the audio thread: parameter changes go through atomics and reach the plugin as
//! events at the start of the next block; changes the plugin makes itself come back the same
//! way. Its whole state (beyond the parameters) can be saved and restored, and its window
//! shown. Everything but the audio processing happens on the CLAP main thread (see
//! `main_thread`).

use clap_sys::audio_buffer::clap_audio_buffer;
use clap_sys::entry::clap_plugin_entry;
use clap_sys::id::clap_id;
use clap_sys::events::*;
use clap_sys::ext::audio_ports::*;
use clap_sys::ext::log::*;
use clap_sys::ext::params::*;
use clap_sys::ext::state::*;
use clap_sys::ext::thread_check::*;
use clap_sys::factory::plugin_factory::*;
use clap_sys::host::clap_host;
use clap_sys::plugin::clap_plugin;
use clap_sys::process::*;
use clap_sys::stream::*;
use clap_sys::version::CLAP_VERSION;
use std::cell::{Cell, UnsafeCell};
use std::collections::HashMap;
use std::ffi::{c_char, c_void, CStr, CString};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;

#[cfg(not(target_os = "macos"))]
mod main_thread;
#[cfg(target_os = "macos")]
#[path = "main_thread_mac.rs"]
mod main_thread;
use main_thread::{run, Send_};

fn string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned()
    }
}

fn fixed_string(chars: &[c_char]) -> String {
    let bytes: Vec<u8> = chars.iter().take_while(|c| **c != 0).map(|c| *c as u8).collect();
    String::from_utf8_lossy(&bytes).into_owned()
}

/// A loaded `.clap` file (initialised once, kept as long as plugins of it exist).
struct Library {
    _library: libloading::Library,
    entry: *const clap_plugin_entry,
}

unsafe impl Send for Library {}
unsafe impl Sync for Library {}

impl Library {
    fn load(path: &Path) -> Result<Self, String> {
        unsafe {
            let library = libloading::Library::new(binary(path)).map_err(|e| e.to_string())?;
            let entry = *library.get::<*const clap_plugin_entry>(b"clap_entry\0").map_err(|e| e.to_string())?;
            if entry.is_null() {
                return Err("no clap_entry".into());
            }
            let c_path = CString::new(path.to_string_lossy().as_bytes()).unwrap_or_default();
            if !(*entry).init.is_some_and(|init| init(c_path.as_ptr())) {
                return Err("the plugin library didn't start".into());
            }
            Ok(Self { _library: library, entry })
        }
    }

    fn factory(&self) -> *const clap_plugin_factory {
        unsafe {
            match (*self.entry).get_factory {
                Some(get) => get(CLAP_PLUGIN_FACTORY_ID.as_ptr()) as *const clap_plugin_factory,
                None => std::ptr::null(),
            }
        }
    }
}

impl Drop for Library {
    fn drop(&mut self) {
        unsafe {
            if let Some(deinit) = (*self.entry).deinit {
                deinit();
            }
        }
    }
}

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

/// The installed CLAP plugins. (The libraries live on the CLAP main thread.)
#[derive(Default)]
pub struct Clap;

#[derive(Default)]
struct Registry {
    libraries: HashMap<PathBuf, Arc<Library>>,
    found: Option<Vec<Description>>,
}

thread_local! {
    /// Main thread only.
    static REGISTRY: std::cell::RefCell<Registry> = std::cell::RefCell::new(Registry::default());
}

/// Folders of the user's choice, looked in after the usual ones.
static EXTRA_PATHS: std::sync::Mutex<Vec<PathBuf>> = std::sync::Mutex::new(Vec::new());

/// Sets the folders looked in besides the usual ones (the next search uses them; see
/// [`Clap::rescan`]).
pub fn set_extra_paths(paths: Vec<PathBuf>) {
    *EXTRA_PATHS.lock().unwrap() = paths;
}

/// Where CLAP plugins are looked for: `$CLAP_PATH`, the platform's usual folders, and the
/// extra ones ([`set_extra_paths`]).
pub fn search_paths() -> Vec<PathBuf> {
    let mut paths = usual_paths();
    for extra in EXTRA_PATHS.lock().unwrap().iter() {
        if !paths.contains(extra) {
            paths.push(extra.clone());
        }
    }
    paths
}

fn usual_paths() -> Vec<PathBuf> {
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
    paths
}

/// The library to load of a `.clap`: the file itself, or on macOS the bundle's executable.
fn binary(path: &Path) -> PathBuf {
    if !path.is_dir() {
        return path.to_path_buf();
    }
    let macos = path.join("Contents/MacOS");
    // Its CFBundleExecutable is (almost always) named like the bundle; else the only file there.
    let named = path.file_stem().map(|stem| macos.join(stem));
    if let Some(named) = named.filter(|n| n.is_file()) {
        return named;
    }
    std::fs::read_dir(&macos)
        .ok()
        .and_then(|entries| entries.flatten().map(|e| e.path()).find(|p| p.is_file()))
        .unwrap_or(macos)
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

/// Main thread.
fn library(path: &Path) -> Result<Arc<Library>, String> {
    if let Some(library) = REGISTRY.with(|r| r.borrow().libraries.get(path).cloned()) {
        return Ok(library);
    }
    let library = Arc::new(Library::load(path)?);
    REGISTRY.with(|r| r.borrow_mut().libraries.insert(path.to_path_buf(), library.clone()));
    Ok(library)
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
        let Ok(library) = library(&file) else { continue };
        let factory = library.factory();
        if factory.is_null() {
            continue;
        }
        unsafe {
            let count = (*factory).get_plugin_count.map_or(0, |f| f(factory));
            for i in 0..count {
                let Some(get) = (*factory).get_plugin_descriptor else { break };
                let d = get(factory, i);
                if d.is_null() {
                    continue;
                }
                let mut features = Vec::new();
                let mut f = (*d).features;
                while !f.is_null() && !(*f).is_null() {
                    features.push(string(*f));
                    f = f.add(1);
                }
                found.push(Description { id: string((*d).id), name: string((*d).name), vendor: string((*d).vendor), path: file.clone(), features });
            }
        }
    }
    found.retain(|d| d.features.iter().any(|f| f == "audio-effect"));
    found.sort_by_key(|d| d.name.to_lowercase());
    REGISTRY.with(|r| r.borrow_mut().found = Some(found.clone()));
    found
}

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
        run(move || {
            let description = effects().into_iter().find(|d| d.id == id).ok_or_else(|| format!("The CLAP plugin {id} isn't installed."))?;
            let library = library(&description.path)?;
            unsafe { Plugin::new(library, &description, sample_rate, block_size.max(16), &values, state.as_deref()) }
        })
    }
}

// --- Host side --------------------------------------------------------------------------

thread_local! {
    static AUDIO_THREAD: Cell<bool> = const { Cell::new(false) };
}

/// What the plugin can ask of us.
/// One per plugin instance: the host struct it was made with, and what it asked for.
pub(crate) struct HostData {
    host: clap_host,
    pub(crate) callback_requested: AtomicBool,
    restart_requested: AtomicBool,
    /// The size the plugin asked its window to have (width << 32 | height; 0: none), and
    /// whether it closed its window itself (taken by the app's window on macOS).
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub(crate) resize_request: AtomicU64,
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub(crate) gui_closed: AtomicBool,
    /// The instance (set once made).
    pub(crate) plugin: Cell<*const clap_plugin>,
}

impl HostData {
    fn new() -> Box<Self> {
        let mut host = Box::new(HostData {
            host: clap_host {
                clap_version: CLAP_VERSION,
                host_data: std::ptr::null_mut(),
                name: c"MasterChain".as_ptr(),
                vendor: c"MasterChain".as_ptr(),
                url: c"".as_ptr(),
                version: c"0.1".as_ptr(),
                get_extension: Some(host_get_extension),
                request_restart: Some(host_request_restart),
                request_process: Some(host_request_process),
                request_callback: Some(host_request_callback),
            },
            callback_requested: AtomicBool::new(false),
            restart_requested: AtomicBool::new(false),
            resize_request: AtomicU64::new(0),
            gui_closed: AtomicBool::new(false),
            plugin: Cell::new(std::ptr::null()),
        });
        host.host.host_data = &*host as *const HostData as *mut c_void;
        host
    }

    #[cfg_attr(target_os = "macos", allow(dead_code))] // timers and file descriptors: Linux
    unsafe fn extension<T>(&self, id: &CStr) -> *const T {
        let plugin = self.plugin.get();
        if plugin.is_null() {
            return std::ptr::null();
        }
        (*plugin).get_extension.map_or(std::ptr::null(), |get| get(plugin, id.as_ptr()) as *const T)
    }

    #[cfg_attr(target_os = "macos", allow(dead_code))] // timers and file descriptors: Linux
    pub(crate) unsafe fn on_timer(&self, id: clap_id) {
        let ext = self.extension::<clap_sys::ext::timer_support::clap_plugin_timer_support>(clap_sys::ext::timer_support::CLAP_EXT_TIMER_SUPPORT);
        if let Some(on_timer) = ext.as_ref().and_then(|e| e.on_timer) {
            on_timer(self.plugin.get(), id);
        }
    }

    #[cfg_attr(target_os = "macos", allow(dead_code))] // timers and file descriptors: Linux
    pub(crate) unsafe fn on_fd(&self, fd: i32, flags: u32) {
        let ext = self.extension::<clap_sys::ext::posix_fd_support::clap_plugin_posix_fd_support>(clap_sys::ext::posix_fd_support::CLAP_EXT_POSIX_FD_SUPPORT);
        if let Some(on_fd) = ext.as_ref().and_then(|e| e.on_fd) {
            on_fd(self.plugin.get(), fd, flags);
        }
    }

    pub(crate) unsafe fn on_main_thread(&self) {
        let plugin = self.plugin.get();
        if let Some(f) = plugin.as_ref().and_then(|p| p.on_main_thread) {
            f(plugin);
        }
    }
}

unsafe extern "C" fn host_get_extension(_: *const clap_host, id: *const c_char) -> *const c_void {
    let id = CStr::from_ptr(id);
    if id == CLAP_EXT_THREAD_CHECK {
        &THREAD_CHECK as *const _ as *const c_void
    } else if id == CLAP_EXT_LOG {
        &LOG as *const _ as *const c_void
    } else if id == CLAP_EXT_PARAMS {
        &HOST_PARAMS as *const _ as *const c_void
    } else if id == CLAP_EXT_STATE {
        &HOST_STATE as *const _ as *const c_void
    } else {
        platform_extension(id)
    }
}

/// Timers, file descriptors and plugin windows: the CLAP main thread's on Linux.
#[cfg(not(target_os = "macos"))]
fn platform_extension(id: &CStr) -> *const c_void {
    if id == clap_sys::ext::timer_support::CLAP_EXT_TIMER_SUPPORT {
        &main_thread::TIMER_SUPPORT as *const _ as *const c_void
    } else if id == clap_sys::ext::posix_fd_support::CLAP_EXT_POSIX_FD_SUPPORT {
        &main_thread::POSIX_FD_SUPPORT as *const _ as *const c_void
    } else if id == clap_sys::ext::gui::CLAP_EXT_GUI {
        &main_thread::HOST_GUI as *const _ as *const c_void
    } else {
        std::ptr::null()
    }
}

/// On macOS plugins have their own run loop (no timers or file descriptors from the host);
/// their windows are embedded into the app's.
#[cfg(target_os = "macos")]
fn platform_extension(id: &CStr) -> *const c_void {
    if id == clap_sys::ext::gui::CLAP_EXT_GUI {
        &main_thread::HOST_GUI as *const _ as *const c_void
    } else {
        std::ptr::null()
    }
}

unsafe fn host_data(host: *const clap_host) -> &'static HostData {
    &*((*host).host_data as *const HostData)
}

unsafe extern "C" fn host_request_restart(host: *const clap_host) {
    host_data(host).restart_requested.store(true, Ordering::Relaxed);
}
unsafe extern "C" fn host_request_process(_: *const clap_host) {}
unsafe extern "C" fn host_request_callback(host: *const clap_host) {
    host_data(host).callback_requested.store(true, Ordering::Relaxed);
    // Linux: the CLAP main thread's loop sees the flag; macOS: a callback on the main queue.
    #[cfg(target_os = "macos")]
    main_thread::request_callback(host_data(host));
}
unsafe extern "C" fn is_main_thread(_: *const clap_host) -> bool {
    main_thread::is_main_thread()
}
unsafe extern "C" fn is_audio_thread(_: *const clap_host) -> bool {
    AUDIO_THREAD.with(|a| a.get())
}
unsafe extern "C" fn log(_: *const clap_host, severity: clap_log_severity, message: *const c_char) {
    if severity >= CLAP_LOG_ERROR {
        eprintln!("CLAP plugin: {}", string(message));
    }
}
unsafe extern "C" fn params_rescan(_: *const clap_host, _: clap_param_rescan_flags) {}
unsafe extern "C" fn params_clear(_: *const clap_host, _: clap_id, _: clap_param_clear_flags) {}
unsafe extern "C" fn params_request_flush(_: *const clap_host) {}
unsafe extern "C" fn state_mark_dirty(_: *const clap_host) {}

static THREAD_CHECK: clap_host_thread_check = clap_host_thread_check { is_main_thread: Some(is_main_thread), is_audio_thread: Some(is_audio_thread) };
static LOG: clap_host_log = clap_host_log { log: Some(log) };
static HOST_PARAMS: clap_host_params = clap_host_params { rescan: Some(params_rescan), clear: Some(params_clear), request_flush: Some(params_request_flush) };
static HOST_STATE: clap_host_state = clap_host_state { mark_dirty: Some(state_mark_dirty) };

/// Parameter events for one block, preallocated.
struct InEvents {
    events: Vec<clap_event_param_value>,
}

unsafe extern "C" fn in_size(list: *const clap_input_events) -> u32 {
    (*((*list).ctx as *const InEvents)).events.len() as u32
}
unsafe extern "C" fn in_get(list: *const clap_input_events, index: u32) -> *const clap_event_header {
    let events = &(*((*list).ctx as *const InEvents)).events;
    events.get(index as usize).map_or(std::ptr::null(), |e| &e.header as *const _)
}

/// Where the plugin's own parameter changes go (e.g. from its window).
struct OutEvents {
    index: HashMap<u32, usize>,
    values: *const [AtomicU64],
    /// Marked for the other instance of a mono plugin as well.
    pending: *const [AtomicBool],
}

unsafe extern "C" fn out_push(list: *const clap_output_events, event: *const clap_event_header) -> bool {
    let out = &*((*list).ctx as *const OutEvents);
    if (*event).space_id == CLAP_CORE_EVENT_SPACE_ID && (*event).type_ == CLAP_EVENT_PARAM_VALUE {
        let e = &*(event as *const clap_event_param_value);
        if let Some(&i) = out.index.get(&e.param_id) {
            (*out.values)[i].store(e.value.to_bits(), Ordering::Relaxed);
            (*out.pending)[i].store(true, Ordering::Release);
        }
    }
    true
}

unsafe extern "C" fn write_bytes(stream: *const clap_ostream, buffer: *const c_void, size: u64) -> i64 {
    let data = &mut *((*stream).ctx as *mut Vec<u8>);
    data.extend_from_slice(std::slice::from_raw_parts(buffer as *const u8, size as usize));
    size as i64
}

unsafe extern "C" fn read_bytes(stream: *const clap_istream, buffer: *mut c_void, size: u64) -> i64 {
    let (data, position) = &mut *((*stream).ctx as *mut (&[u8], usize));
    let n = (size as usize).min(data.len() - *position);
    std::ptr::copy_nonoverlapping(data.as_ptr().add(*position), buffer as *mut u8, n);
    *position += n;
    n as i64
}

/// One instance of the plugin.
struct Instance {
    host: Box<HostData>,
    plugin: *const clap_plugin,
    params: *const clap_plugin_params,
    state: *const clap_plugin_state,
    /// Channels of the main input and output port.
    inputs: u32,
    outputs: u32,
    /// Channels of every port (main first; the others get silence / are discarded).
    input_ports: Vec<u32>,
    output_ports: Vec<u32>,
    /// Channel pointers per port and the port buffers, made once (the main port's pointers
    /// are set each block).
    in_ptrs: UnsafeCell<Vec<Vec<*mut f32>>>,
    out_ptrs: UnsafeCell<Vec<Vec<*mut f32>>>,
    in_buffers: UnsafeCell<Vec<clap_audio_buffer>>,
    out_buffers: UnsafeCell<Vec<clap_audio_buffer>>,
    started: Cell<bool>,
}

/// A loaded CLAP effect, stereo in and out.
pub struct Plugin {
    _library: Arc<Library>,
    pub id: String,
    pub name: String,
    pub sample_rate: f64,
    block_size: usize,
    pub params: Vec<Param>,
    values: Box<[AtomicU64]>,
    /// Values set from outside, waiting for the next block.
    pending: Box<[AtomicBool]>,
    /// One stereo instance, or two for a mono plugin.
    instances: Vec<Instance>,
    events: UnsafeCell<InEvents>,
    out: Box<OutEvents>,
    /// Input copies (left, right), a spare and a discard buffer.
    scratch: UnsafeCell<[Vec<f32>; 4]>,
    silence: Box<[f32]>,
    steady_time: Cell<i64>,
}

// Used by one thread at a time for processing (the audio thread); everything else is atomics.
unsafe impl Send for Plugin {}
unsafe impl Sync for Plugin {}

impl Plugin {
    unsafe fn new(library: Arc<Library>, description: &Description, sample_rate: f64, block_size: usize, values: &[(u32, f64)], state: Option<&[u8]>) -> Result<Self, String> {
        let factory = library.factory();
        let create = (*factory).create_plugin.ok_or("no plugin factory")?;
        let id = CString::new(description.id.as_str()).unwrap_or_default();

        let make = || -> Result<Instance, String> {
            let host = HostData::new();
            let plugin = create(factory, &host.host, id.as_ptr());
            if plugin.is_null() {
                return Err(format!("{} couldn't be started.", description.name));
            }
            host.plugin.set(plugin);
            main_thread::register_host(&*host);
            if !(*plugin).init.is_some_and(|init| init(plugin)) {
                main_thread::unregister_host(&*host);
                if let Some(destroy) = (*plugin).destroy {
                    destroy(plugin);
                }
                return Err(format!("{} couldn't be started.", description.name));
            }
            let extension = |name: &CStr| (*plugin).get_extension.map_or(std::ptr::null(), |get| get(plugin, name.as_ptr()));
            let ports = extension(CLAP_EXT_AUDIO_PORTS) as *const clap_plugin_audio_ports;
            let channels = |input: bool| -> Vec<u32> {
                if ports.is_null() {
                    return vec![2];
                }
                let (Some(count), Some(get)) = ((*ports).count, (*ports).get) else { return vec![2] };
                (0..count(plugin, input))
                    .map(|i| {
                        let mut info: clap_audio_port_info = std::mem::zeroed();
                        if get(plugin, i, input, &mut info) {
                            info.channel_count
                        } else {
                            2
                        }
                    })
                    .collect()
            };
            let (input_ports, output_ports) = (channels(true), channels(false));
            Ok(Instance {
                host,
                plugin,
                params: extension(CLAP_EXT_PARAMS) as *const clap_plugin_params,
                state: extension(CLAP_EXT_STATE) as *const clap_plugin_state,
                inputs: input_ports.first().copied().unwrap_or(0),
                outputs: output_ports.first().copied().unwrap_or(0),
                input_ports,
                output_ports,
                in_ptrs: UnsafeCell::new(Vec::new()),
                out_ptrs: UnsafeCell::new(Vec::new()),
                in_buffers: UnsafeCell::new(Vec::new()),
                out_buffers: UnsafeCell::new(Vec::new()),
                started: Cell::new(false),
            })
        };
        let first = make()?;
        if first.inputs == 0 || first.outputs == 0 {
            destroy(&first);
            return Err(format!("{} isn't an effect (no audio in and out).", description.name));
        }
        let mut instances = vec![first];
        if instances[0].inputs == 1 && instances[0].outputs == 1 {
            instances.push(make()?); // mono: one per channel
        }

        // Parameters (from the first instance).
        let mut params = Vec::new();
        let p = instances[0].params;
        if !p.is_null() {
            let count = (*p).count.map_or(0, |c| c(instances[0].plugin));
            for i in 0..count {
                let mut info: clap_param_info = std::mem::zeroed();
                if !(*p).get_info.is_some_and(|g| g(instances[0].plugin, i, &mut info)) {
                    continue;
                }
                if info.flags & (CLAP_PARAM_IS_HIDDEN | CLAP_PARAM_IS_READONLY) != 0 {
                    continue;
                }
                let stepped = info.flags & CLAP_PARAM_IS_STEPPED != 0;
                let mut choices = Vec::new();
                if stepped && info.max_value - info.min_value <= 32.0 {
                    if let Some(text) = (*p).value_to_text {
                        let mut v = info.min_value;
                        while v <= info.max_value + 1e-9 {
                            let mut buffer = [0 as c_char; 64];
                            if text(instances[0].plugin, info.id, v, buffer.as_mut_ptr(), 64) {
                                choices.push(fixed_string(&buffer));
                            } else {
                                choices.clear();
                                break;
                            }
                            v += 1.0;
                        }
                    }
                }
                params.push(Param {
                    id: info.id,
                    name: fixed_string(&info.name),
                    module: fixed_string(&info.module),
                    min: info.min_value,
                    max: info.max_value,
                    default: info.default_value,
                    stepped,
                    choices,
                });
            }
        }

        // The saved state first, then saved parameter values.
        if let Some(state) = state.filter(|s| !s.is_empty()) {
            for instance in &instances {
                if !instance.state.is_null() {
                    if let Some(load) = (*instance.state).load {
                        let mut ctx: (&[u8], usize) = (state, 0);
                        let stream = clap_istream { ctx: &mut ctx as *mut _ as *mut c_void, read: Some(read_bytes) };
                        load(instance.plugin, &stream);
                    }
                }
            }
        }
        let current = |id: u32, default: f64| -> f64 {
            let mut v = default;
            if !p.is_null() {
                if let Some(get) = (*p).get_value {
                    get(instances[0].plugin, id, &mut v);
                }
            }
            v
        };
        let value_atomics: Box<[AtomicU64]> = params
            .iter()
            .map(|param| {
                let v = values.iter().find(|(id, _)| *id == param.id).map_or_else(|| current(param.id, param.default), |(_, v)| *v);
                AtomicU64::new(v.clamp(param.min.min(param.max), param.max.max(param.min)).to_bits())
            })
            .collect();
        // Saved values are sent with the first block.
        let pending: Box<[AtomicBool]> = params.iter().map(|param| AtomicBool::new(values.iter().any(|(id, _)| *id == param.id))).collect();

        for instance in &instances {
            if !(*instance.plugin).activate.is_some_and(|a| a(instance.plugin, sample_rate, 1, block_size as u32)) {
                for i in &instances {
                    destroy(i);
                }
                return Err(format!("{} couldn't be activated.", description.name));
            }
        }
        let index = params.iter().enumerate().map(|(i, p)| (p.id, i)).collect();
        let count = params.len();
        let mut plugin = Plugin {
            _library: library,
            id: description.id.clone(),
            name: description.name.clone(),
            sample_rate,
            block_size,
            params,
            values: value_atomics,
            pending,
            instances,
            events: UnsafeCell::new(InEvents { events: Vec::with_capacity(count) }),
            out: Box::new(OutEvents {
                index,
                values: std::ptr::null::<[AtomicU64; 0]>() as *const [AtomicU64],
                pending: std::ptr::null::<[AtomicBool; 0]>() as *const [AtomicBool],
            }),
            scratch: UnsafeCell::new([vec![0.0; block_size], vec![0.0; block_size], vec![0.0; block_size], vec![0.0; block_size]]),
            silence: vec![0.0; block_size].into_boxed_slice(),
            steady_time: Cell::new(0),
        };
        plugin.out.values = &*plugin.values as *const [AtomicU64];
        plugin.out.pending = &*plugin.pending as *const [AtomicBool];
        // Buffers for every port: the main ports' pointers are filled in each block; other
        // inputs read silence, other outputs write into a buffer nobody reads.
        let silence = plugin.silence.as_ptr() as *mut f32;
        let discard = (*plugin.scratch.get())[3].as_mut_ptr();
        for instance in &plugin.instances {
            let in_ptrs = &mut *instance.in_ptrs.get();
            let out_ptrs = &mut *instance.out_ptrs.get();
            *in_ptrs = instance.input_ports.iter().map(|&c| vec![silence; c.max(1) as usize]).collect();
            *out_ptrs = instance.output_ports.iter().map(|&c| vec![discard; c.max(1) as usize]).collect();
            let buffer = |ptrs: &mut Vec<*mut f32>, channels: u32| clap_audio_buffer {
                data32: ptrs.as_mut_ptr(),
                data64: std::ptr::null_mut(),
                channel_count: channels,
                latency: 0,
                constant_mask: 0,
            };
            *instance.in_buffers.get() = in_ptrs.iter_mut().zip(&instance.input_ports).map(|(p, &c)| buffer(p, c)).collect();
            *instance.out_buffers.get() = out_ptrs.iter_mut().zip(&instance.output_ports).map(|(p, &c)| buffer(p, c)).collect();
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

    /// The plugin's latency in frames (CLAP latency extension; 0 without), read on the main
    /// thread – the host delays the dry signal by it.
    pub fn latency(&self) -> u32 {
        let plugin = Send_(self.instances[0].plugin);
        run(move || unsafe {
            let plugin = plugin.get();
            let ext = (*plugin).get_extension.map_or(std::ptr::null(), |get| get(plugin, clap_sys::ext::latency::CLAP_EXT_LATENCY.as_ptr()))
                as *const clap_sys::ext::latency::clap_plugin_latency;
            ext.as_ref().and_then(|e| e.get).map_or(0, |get| get(plugin))
        })
    }

    /// The plugin's whole state, to save with the slot.
    pub fn save_state(&self) -> Option<Vec<u8>> {
        let instance = &self.instances[0];
        let (plugin, state) = (Send_(instance.plugin), Send_(instance.state));
        run(move || unsafe {
            let save = state.get().as_ref()?.save?;
            let mut data = Vec::new();
            let stream = clap_ostream { ctx: &mut data as *mut Vec<u8> as *mut c_void, write: Some(write_bytes) };
            save(plugin.get(), &stream).then_some(data)
        })
    }

    /// Whether the plugin has a window MasterChain can show (X11).
    pub fn has_gui(&self) -> bool {
        let plugin = Send_(self.instances[0].plugin);
        run(move || unsafe { main_thread::has_gui(plugin.get()) })
    }

    /// Opens the plugin's window (in the process running the plugin; needs DISPLAY).
    pub fn open_gui(&self, title: &str) -> Result<(), String> {
        let (plugin, host, title) = (Send_(self.instances[0].plugin), Send_(&*self.instances[0].host as *const HostData), title.to_string());
        run(move || unsafe { main_thread::open_gui(plugin.get(), host.get(), &title) })
    }

    pub fn close_gui(&self) {
        let (plugin, host) = (Send_(self.instances[0].plugin), Send_(&*self.instances[0].host as *const HostData));
        run(move || unsafe { main_thread::close_gui(plugin.get(), host.get()) });
    }

    /// macOS: puts the plugin's window into `parent` (an NSView, main thread) and shows it;
    /// returns its size in points.
    #[cfg(target_os = "macos")]
    pub fn open_gui_in(&self, parent: *mut c_void) -> Result<(u32, u32), String> {
        let (plugin, host, parent) = (Send_(self.instances[0].plugin), Send_(&*self.instances[0].host as *const HostData), Send_(parent));
        run(move || unsafe { main_thread::open_gui_in(plugin.get(), host.get(), parent.get()) })
    }

    /// macOS: whether the user may resize the plugin's window.
    #[cfg(target_os = "macos")]
    pub fn gui_can_resize(&self) -> bool {
        let plugin = Send_(self.instances[0].plugin);
        run(move || unsafe { main_thread::gui_can_resize(plugin.get()) })
    }

    /// macOS: asks the plugin's window for this size; the size it took, or None.
    #[cfg(target_os = "macos")]
    pub fn set_gui_size(&self, width: u32, height: u32) -> Option<(u32, u32)> {
        let plugin = Send_(self.instances[0].plugin);
        run(move || unsafe { main_thread::set_gui_size(plugin.get(), width, height) })
    }

    /// macOS: the size the plugin asked its window to have since the last call.
    #[cfg(target_os = "macos")]
    pub fn take_gui_resize_request(&self) -> Option<(u32, u32)> {
        let packed = self.instances[0].host.resize_request.swap(0, Ordering::Relaxed);
        (packed != 0).then(|| ((packed >> 32) as u32, packed as u32))
    }

    /// macOS: whether the plugin closed its window itself since the last call.
    #[cfg(target_os = "macos")]
    pub fn take_gui_closed(&self) -> bool {
        self.instances[0].host.gui_closed.swap(false, Ordering::Relaxed)
    }

    pub fn gui_open(&self) -> bool {
        let host = Send_(&*self.instances[0].host as *const HostData);
        run(move || main_thread::gui_open(host.get()))
    }

    /// Audio thread only: processes a stereo block in place.
    pub fn process(&self, left: &mut [f32], right: &mut [f32]) {
        AUDIO_THREAD.with(|a| a.set(true));
        let frames = left.len().min(right.len());
        for start in (0..frames).step_by(self.block_size) {
            let end = (start + self.block_size).min(frames);
            unsafe { self.process_block(&mut left[start..end], &mut right[start..end]) };
        }
    }

    unsafe fn process_block(&self, left: &mut [f32], right: &mut [f32]) {
        let n = left.len();
        let scratch = &mut *self.scratch.get();
        let [in_l, in_r, spare, discard] = scratch;
        in_l[..n].copy_from_slice(left);
        in_r[..n].copy_from_slice(right);

        let events = &mut *self.events.get();
        events.events.clear();
        for (i, param) in self.params.iter().enumerate() {
            if self.pending[i].swap(false, Ordering::Acquire) {
                events.events.push(clap_event_param_value {
                    header: clap_event_header {
                        size: std::mem::size_of::<clap_event_param_value>() as u32,
                        time: 0,
                        space_id: CLAP_CORE_EVENT_SPACE_ID,
                        type_: CLAP_EVENT_PARAM_VALUE,
                        flags: 0,
                    },
                    param_id: param.id,
                    cookie: std::ptr::null_mut(),
                    note_id: -1,
                    port_index: -1,
                    channel: -1,
                    key: -1,
                    value: f64::from_bits(self.values[i].load(Ordering::Relaxed)),
                });
            }
        }
        let in_events = clap_input_events { ctx: events as *mut InEvents as *mut c_void, size: Some(in_size), get: Some(in_get) };
        let out_events = clap_output_events { ctx: &*self.out as *const OutEvents as *mut c_void, try_push: Some(out_push) };

        let stereo = self.instances.len() == 1;
        for (k, instance) in self.instances.iter().enumerate() {
            if !instance.started.get() {
                let ok = (*instance.plugin).start_processing.is_none_or(|s| s(instance.plugin));
                instance.started.set(ok);
                if !ok {
                    continue;
                }
            }
            // The main ports: the signal in, the result out (extra channels: silence / spare).
            let ins: [*mut f32; 2] = if stereo { [in_l.as_mut_ptr(), in_r.as_mut_ptr()] } else if k == 0 { [in_l.as_mut_ptr(); 2] } else { [in_r.as_mut_ptr(); 2] };
            let outs: [*mut f32; 2] = if stereo { [left.as_mut_ptr(), right.as_mut_ptr()] } else if k == 0 { [left.as_mut_ptr(), spare.as_mut_ptr()] } else { [right.as_mut_ptr(), spare.as_mut_ptr()] };
            let in_ptrs = &mut *instance.in_ptrs.get();
            let out_ptrs = &mut *instance.out_ptrs.get();
            if let Some(main) = in_ptrs.first_mut() {
                for (c, ptr) in main.iter_mut().enumerate() {
                    *ptr = if c < 2 { ins[c] } else { self.silence.as_ptr() as *mut f32 };
                }
            }
            if let Some(main) = out_ptrs.first_mut() {
                for (c, ptr) in main.iter_mut().enumerate() {
                    *ptr = if c < 2 { outs[c] } else { discard.as_mut_ptr() };
                }
            }
            let in_buffers = &*instance.in_buffers.get();
            let out_buffers = &mut *instance.out_buffers.get();
            let process = clap_process {
                steady_time: self.steady_time.get(),
                frames_count: n as u32,
                transport: std::ptr::null(),
                audio_inputs: in_buffers.as_ptr(),
                audio_outputs: out_buffers.as_mut_ptr(),
                audio_inputs_count: in_buffers.len() as u32,
                audio_outputs_count: out_buffers.len() as u32,
                in_events: &in_events,
                out_events: &out_events,
            };
            if let Some(run) = (*instance.plugin).process {
                run(instance.plugin, &process);
            }
        }
        // A stereo-in, mono-out plugin: the same signal on both sides.
        if stereo && self.instances[0].outputs == 1 {
            right.copy_from_slice(left);
        }
        self.steady_time.set(self.steady_time.get() + n as i64);
    }
}

unsafe fn destroy(instance: &Instance) {
    main_thread::unregister_host(&*instance.host);
    if let Some(destroy) = (*instance.plugin).destroy {
        destroy(instance.plugin);
    }
}

impl Drop for Plugin {
    fn drop(&mut self) {
        // On the main thread, where the plugin was made.
        let instances = Send_(std::mem::take(&mut self.instances));
        run(move || unsafe {
            let instances = instances;
            for instance in &instances.0 {
                main_thread::close_gui(instance.plugin, &*instance.host);
                if instance.started.get() {
                    if let Some(stop) = (*instance.plugin).stop_processing {
                        stop(instance.plugin);
                    }
                }
                if let Some(deactivate) = (*instance.plugin).deactivate {
                    deactivate(instance.plugin);
                }
                destroy(instance);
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
                }
                Err(e) => eprintln!("{}: {e}", d.name),
            }
        }
    }

    #[test]
    fn three_band_eq_gain() {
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

        // Its window (when there's a display).
        assert!(plugin.has_gui());
        if std::env::var_os("DISPLAY").is_some() {
            plugin.open_gui("3 Band EQ – test").unwrap();
            std::thread::sleep(std::time::Duration::from_millis(500));
            assert!(plugin.gui_open());
            plugin.close_gui();
            assert!(!plugin.gui_open());
        }
    }
}
