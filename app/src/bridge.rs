//! Effects in a process of their own ("Own process", like REAPER's bridging): a plugin that
//! crashes takes only its own process down – that effect's audio then passes through, the rest
//! of the chain and the service keep running.
//!
//! The service starts `masterchain plugin-host <socket> <shared memory> <rate> <block>`. Audio
//! goes through shared memory, block by block, synchronously within the audio callback (no
//! extra latency): the service writes the block, raises `request` and waits (futex) for `done`;
//! the host process processes and raises `done`. If no answer comes in time, the effect counts
//! as crashed and its audio passes through. Everything else (values, info, state, JSFX graphics,
//! plugin windows) goes through the host's own socket with the service's protocol.

use crate::control::{read_message, write_message};
use crate::service::{gfx_menu_choice, gfx_request, info_clap, info_jsfx, info_lv2, start_gfx_thread, PluginInfo};
use masterchain_core::effects::EffectKind;
use masterchain_core::json;
use masterchain_ysfx::Jsfx;
use std::io::BufReader;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use uuid::Uuid;

const MAX_FRAMES: usize = 8192;

/// The block shared between the service and a host process.
#[repr(C)]
struct SharedBlock {
    request: AtomicU32,
    done: AtomicU32,
    frames: AtomicU32,
    _pad: u32,
    left: [f32; MAX_FRAMES],
    right: [f32; MAX_FRAMES],
}

fn futex_wait(word: &AtomicU32, expected: u32, timeout: Duration) {
    let ts = libc::timespec { tv_sec: timeout.as_secs() as libc::time_t, tv_nsec: timeout.subsec_nanos() as libc::c_long };
    unsafe {
        libc::syscall(libc::SYS_futex, word as *const AtomicU32, libc::FUTEX_WAIT, expected, &ts as *const libc::timespec, std::ptr::null::<u32>(), 0);
    }
}

fn futex_wake(word: &AtomicU32) {
    unsafe {
        libc::syscall(libc::SYS_futex, word as *const AtomicU32, libc::FUTEX_WAKE, i32::MAX, std::ptr::null::<libc::timespec>(), std::ptr::null::<u32>(), 0);
    }
}

/// A shared-memory mapping of a [`SharedBlock`].
struct Mapping {
    block: *mut SharedBlock,
}

unsafe impl Send for Mapping {}
unsafe impl Sync for Mapping {}

impl Mapping {
    fn open(path: &Path, create: bool) -> Result<Self, String> {
        let file = std::fs::OpenOptions::new().read(true).write(true).create(create).truncate(false).open(path).map_err(|e| format!("{}: {e}", path.display()))?;
        let size = std::mem::size_of::<SharedBlock>();
        if create {
            file.set_len(size as u64).map_err(|e| e.to_string())?;
        }
        use std::os::fd::AsRawFd;
        let ptr = unsafe { libc::mmap(std::ptr::null_mut(), size, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_SHARED, file.as_raw_fd(), 0) };
        if ptr == libc::MAP_FAILED {
            return Err("shared memory couldn't be mapped".into());
        }
        Ok(Self { block: ptr as *mut SharedBlock })
    }

    fn block(&self) -> &SharedBlock {
        unsafe { &*self.block }
    }

    #[allow(clippy::mut_from_ref)]
    unsafe fn buffers(&self) -> (&mut [f32; MAX_FRAMES], &mut [f32; MAX_FRAMES]) {
        (&mut (*self.block).left, &mut (*self.block).right)
    }
}

impl Drop for Mapping {
    fn drop(&mut self) {
        unsafe {
            libc::munmap(self.block as *mut libc::c_void, std::mem::size_of::<SharedBlock>());
        }
    }
}

// --- Service side --------------------------------------------------------------------------

/// The audio side of a host process, for the audio thread.
pub struct BridgeAudio {
    map: Mapping,
    dead: AtomicBool,
    sample_rate: f64,
}

impl BridgeAudio {
    /// Audio thread: has the host process process a block; passes it through if it doesn't
    /// answer in time (it's then taken as crashed).
    pub fn process(&self, left: &mut [f32], right: &mut [f32]) {
        if self.dead.load(Ordering::Relaxed) {
            return;
        }
        let n = left.len().min(right.len()).min(MAX_FRAMES);
        let block = self.map.block();
        unsafe {
            let (l, r) = self.map.buffers();
            l[..n].copy_from_slice(&left[..n]);
            r[..n].copy_from_slice(&right[..n]);
        }
        block.frames.store(n as u32, Ordering::Relaxed);
        let sequence = block.request.load(Ordering::Relaxed).wrapping_add(1);
        block.request.store(sequence, Ordering::Release);
        futex_wake(&block.request);
        // Twice the block's time and a margin: a host that takes longer has hung or crashed.
        let deadline = Instant::now() + Duration::from_secs_f64(2.0 * n as f64 / self.sample_rate) + Duration::from_millis(3);
        loop {
            let done = block.done.load(Ordering::Acquire);
            if done == sequence {
                break;
            }
            let now = Instant::now();
            if now >= deadline {
                self.dead.store(true, Ordering::Relaxed);
                return;
            }
            futex_wait(&block.done, done, deadline - now);
        }
        unsafe {
            let (l, r) = self.map.buffers();
            left[..n].copy_from_slice(&l[..n]);
            right[..n].copy_from_slice(&r[..n]);
        }
    }

    pub fn crashed(&self) -> bool {
        self.dead.load(Ordering::Relaxed)
    }
}

/// An effect running in its own process.
pub struct Bridge {
    /// What was loaded (kind and file/URI/ID) and at which sample rate.
    pub key: String,
    pub audio: Arc<BridgeAudio>,
    pub info: PluginInfo,
    child: Mutex<std::process::Child>,
    socket: PathBuf,
    shm: PathBuf,
    /// The values last sent (to send only changes).
    pub last_values: Mutex<String>,
}

/// What identifies a loaded effect (a different one needs a new process).
pub fn key_of(kind: &EffectKind, sample_rate: f64) -> String {
    let id = match kind {
        EffectKind::Jsfx { path, .. } => format!("jsfx:{path}"),
        EffectKind::Lv2 { uri, .. } => format!("lv2:{uri}"),
        EffectKind::Clap { id, .. } => format!("clap:{id}"),
        _ => "other".into(),
    };
    format!("{id}@{sample_rate}")
}

impl Bridge {
    /// Starts a host process and loads the effect in it.
    pub fn start(slot: Uuid, kind: &EffectKind, import_root: Option<&str>, sample_rate: f64, block_size: usize) -> Result<Self, String> {
        let dir = crate::control::socket_path().parent().map(Path::to_path_buf).unwrap_or_else(std::env::temp_dir);
        let shm_dir = if Path::new("/dev/shm").is_dir() { PathBuf::from("/dev/shm") } else { dir.clone() };
        let tag = format!("{}-{slot}", std::process::id());
        let socket = dir.join(format!("masterchain-host-{tag}.sock"));
        let shm = shm_dir.join(format!("masterchain-host-{tag}"));
        let _ = std::fs::remove_file(&socket);
        let map = Mapping::open(&shm, true)?;
        let exe = std::env::current_exe().map_err(|e| e.to_string())?;
        let mut command = std::process::Command::new(exe);
        command.arg("plugin-host").arg(&socket).arg(&shm).arg(sample_rate.to_string()).arg(block_size.to_string());
        let child = command.spawn().map_err(|e| format!("The plugin's process couldn't be started: {e}"))?;
        let deadline = Instant::now() + Duration::from_secs(5);
        while UnixStream::connect(&socket).is_err() {
            if Instant::now() > deadline {
                return Err("The plugin's process didn't start.".into());
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let mut bridge = Bridge {
            key: key_of(kind, sample_rate),
            audio: Arc::new(BridgeAudio { map, dead: AtomicBool::new(false), sample_rate }),
            info: PluginInfo::default(),
            child: Mutex::new(child),
            socket,
            shm,
            last_values: Mutex::new(String::new()),
        };
        let kind_json = json::to_string(kind).map_err(|e| e.to_string())?.replace('\n', " ");
        let answer = bridge.request(&format!("load {slot} {}\t{kind_json}", import_root.unwrap_or("")))?;
        bridge.info = json::from_str(&answer).map_err(|e| e.to_string())?;
        *bridge.last_values.lock().unwrap() = kind_json;
        Ok(bridge)
    }

    /// A request to the host process (a connection of its own each time, so a JSFX menu that
    /// waits doesn't hold up anything else).
    pub fn request(&self, line: &str) -> Result<String, String> {
        let stream = UnixStream::connect(&self.socket).map_err(|_| "The plugin's process has quit.".to_string())?;
        stream.set_read_timeout(Some(Duration::from_secs(150))).map_err(|e| e.to_string())?;
        let mut reader = BufReader::new(stream);
        write_message(reader.get_mut(), line).map_err(|e| e.to_string())?;
        let answer = read_message(&mut reader).map_err(|e| e.to_string())?.ok_or("The plugin's process has quit.")?;
        match answer.split_once(' ').unwrap_or((&answer, "")) {
            ("ok", rest) => Ok(rest.to_string()),
            (_, rest) => Err(rest.to_string()),
        }
    }

    /// Whether the host process is still there and answering.
    pub fn alive(&self) -> bool {
        !self.audio.crashed() && self.child.lock().map(|mut c| matches!(c.try_wait(), Ok(None))).unwrap_or(false)
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        if let Ok(mut child) = self.child.lock() {
            let _ = child.kill();
            let _ = child.wait();
        }
        let _ = std::fs::remove_file(&self.socket);
        let _ = std::fs::remove_file(&self.shm);
    }
}

// --- Host process side ---------------------------------------------------------------------

enum Loaded {
    Jsfx(Arc<Jsfx>, String),
    Lv2(Arc<masterchain_lv2::Plugin>),
    Clap(Arc<masterchain_clap::Plugin>),
}

struct Host {
    slot: Uuid,
    plugin: Loaded,
}

static HOST: OnceLock<Host> = OnceLock::new();

/// `masterchain plugin-host <socket> <shared memory> <rate> <block>`
pub fn host(socket: &str, shm: &str, sample_rate: f64, block_size: usize) -> Result<(), String> {
    let map = Arc::new(Mapping::open(Path::new(shm), false)?);
    // Ends with the service (whose child it is). (Not PR_SET_PDEATHSIG: that follows the
    // thread that started it, which ends long before the service.)
    let service = unsafe { libc::getppid() };
    std::thread::spawn(move || loop {
        std::thread::sleep(Duration::from_millis(500));
        if unsafe { libc::getppid() } != service {
            std::process::exit(0);
        }
    });
    let listener = UnixListener::bind(socket).map_err(|e| e.to_string())?;
    {
        let map = map.clone();
        std::thread::Builder::new().name("plugin-audio".into()).spawn(move || audio_loop(&map)).map_err(|e| e.to_string())?;
    }
    start_gfx_thread();
    let options = (sample_rate, block_size);
    for stream in listener.incoming().flatten() {
        std::thread::spawn(move || serve(stream, options));
    }
    Ok(())
}

fn audio_loop(map: &Mapping) {
    unsafe {
        // Real-time priority if allowed (the service's audio thread waits for this one).
        let param = libc::sched_param { sched_priority: 70 };
        libc::pthread_setschedparam(libc::pthread_self(), libc::SCHED_FIFO, &param);
    }
    let block = map.block();
    let mut last = block.request.load(Ordering::Acquire);
    loop {
        futex_wait(&block.request, last, Duration::from_secs(1));
        let sequence = block.request.load(Ordering::Acquire);
        if sequence == last {
            continue;
        }
        let n = (block.frames.load(Ordering::Relaxed) as usize).min(MAX_FRAMES);
        if let Some(host) = HOST.get() {
            let (l, r) = unsafe { map.buffers() };
            let (l, r) = (&mut l[..n], &mut r[..n]);
            match &host.plugin {
                Loaded::Jsfx(fx, _) => fx.process(l, r),
                Loaded::Lv2(p) => p.process(l, r),
                Loaded::Clap(p) => p.process(l, r),
            }
        }
        block.done.store(sequence, Ordering::Release);
        futex_wake(&block.done);
        last = sequence;
    }
}

fn serve(stream: UnixStream, options: (f64, usize)) {
    let Ok(mut writer) = stream.try_clone() else { return };
    let mut reader = BufReader::new(stream);
    while let Ok(Some(line)) = read_message(&mut reader) {
        let text = match handle(&line, options) {
            Ok(text) => format!("ok {text}"),
            Err(text) => format!("error {text}"),
        };
        if write_message(&mut writer, &text).is_err() {
            break;
        }
    }
}

fn loaded() -> Result<&'static Host, String> {
    HOST.get().ok_or_else(|| "Nothing loaded.".to_string())
}

fn handle(line: &str, (sample_rate, block_size): (f64, usize)) -> Result<String, String> {
    let (command, rest) = line.split_once(' ').unwrap_or((line, ""));
    match command {
        "load" => {
            let (head, kind_json) = rest.split_once('\t').ok_or("load <slot> <root>\\t<kind>")?;
            let (slot, root) = head.split_once(' ').unwrap_or((head, ""));
            let slot: Uuid = slot.parse().map_err(|_| "bad slot")?;
            let kind: EffectKind = json::from_str(kind_json).map_err(|e| e.to_string())?;
            let plugin = match &kind {
                EffectKind::Jsfx { path, sliders } => {
                    let values: Vec<(u32, f64)> = sliders.iter().map(|(k, v)| (*k, *v)).collect();
                    let root = Some(root).filter(|r| !r.is_empty());
                    Loaded::Jsfx(Arc::new(Jsfx::load_with_root(path, root, sample_rate, block_size, &values)?), path.clone())
                }
                EffectKind::Lv2 { uri, controls, .. } => {
                    let values: Vec<(String, f32)> = controls.iter().map(|(k, v)| (k.clone(), *v)).collect();
                    Loaded::Lv2(Arc::new(masterchain_lv2::World::load().instantiate(uri, sample_rate, block_size, &values)?))
                }
                EffectKind::Clap { id, params, state, .. } => {
                    let values: Vec<(u32, f64)> = params.iter().map(|(k, v)| (*k, *v)).collect();
                    Loaded::Clap(Arc::new(masterchain_clap::Clap::new().instantiate(id, sample_rate, block_size, &values, state.as_deref())?))
                }
                _ => return Err("This effect doesn't run in a process of its own.".into()),
            };
            HOST.set(Host { slot, plugin }).map_err(|_| "Already loaded.")?;
            handle("info", (sample_rate, block_size))
        }
        "info" => {
            let host = loaded()?;
            let info = match &host.plugin {
                Loaded::Jsfx(fx, path) => info_jsfx(host.slot, path, fx),
                Loaded::Lv2(p) => info_lv2(host.slot, p),
                Loaded::Clap(p) => info_clap(host.slot, p),
            };
            json::to_string(&info).map(|t| t.replace('\n', " ")).map_err(|e| e.to_string())
        }
        // The effect's values as the service has them: changes are passed on.
        "set" => {
            let kind: EffectKind = json::from_str(rest).map_err(|e| e.to_string())?;
            match (&loaded()?.plugin, &kind) {
                (Loaded::Jsfx(fx, _), EffectKind::Jsfx { sliders, .. }) => {
                    for (&i, &v) in sliders {
                        if fx.slider(i) != v {
                            fx.set_slider(i, v);
                        }
                    }
                }
                (Loaded::Lv2(p), EffectKind::Lv2 { controls, .. }) => {
                    for (s, &v) in controls {
                        if p.value(s).is_some_and(|c| c != v) {
                            p.set(s, v);
                        }
                    }
                }
                (Loaded::Clap(p), EffectKind::Clap { params, .. }) => {
                    for (&id, &v) in params {
                        if p.value(id).is_some_and(|c| c != v) {
                            p.set(id, v);
                        }
                    }
                }
                _ => {}
            }
            Ok(String::new())
        }
        // Current values (the effect may change them itself), as "key=value" pairs.
        "values" => Ok(match &loaded()?.plugin {
            Loaded::Jsfx(fx, _) => fx.slider_values().iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join(" "),
            Loaded::Lv2(p) => p.values().iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join(" "),
            Loaded::Clap(p) => p.values().iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join(" "),
        }),
        "state" => match &loaded()?.plugin {
            Loaded::Clap(p) => {
                use base64::Engine;
                Ok(p.save_state().map(|s| base64::engine::general_purpose::STANDARD.encode(s)).unwrap_or_default())
            }
            _ => Ok(String::new()),
        },
        "lv2-values" | "lv2-outputs" | "lv2-set" => {
            let Loaded::Lv2(p) = &loaded()?.plugin else { return Err("Not an LV2 effect.".into()) };
            match command {
                "lv2-set" => {
                    let mut words = rest.split_whitespace();
                    let (symbol, value) = (words.next().unwrap_or(""), words.next().and_then(|v| v.parse().ok()).unwrap_or(0.0));
                    p.set(symbol, value);
                    Ok(String::new())
                }
                "lv2-outputs" => Ok(p.output_values().iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join(" ")),
                _ => {
                    let controls = p.values().into_iter().map(|(s, v)| format!("{s}={v}"));
                    let outputs = p.output_values().into_iter().map(|(k, v)| format!("#{k}={v}"));
                    Ok(controls.chain(outputs).collect::<Vec<_>>().join(" "))
                }
            }
        }
        "gui-open" | "clap-gui" => {
            let Loaded::Clap(p) = &loaded()?.plugin else { return Err("Not a CLAP effect.".into()) };
            if command == "gui-open" {
                return Ok(if p.gui_open() { "1" } else { "0" }.into());
            }
            let (action, title) = rest.split_once(' ').unwrap_or((rest, ""));
            if action == "close" {
                p.close_gui();
                Ok(String::new())
            } else {
                p.open_gui(title).map(|_| String::new())
            }
        }
        "gfx" => {
            let host = loaded()?;
            gfx_request(rest, &|slot| match &host.plugin {
                Loaded::Jsfx(fx, _) if slot == host.slot => Some(fx.clone()),
                _ => None,
            })
        }
        "gfx-menu" => gfx_menu_choice(rest),
        _ => Err(format!("Unknown command “{command}”.")),
    }
}
