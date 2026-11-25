//! The CLAP main thread on macOS: the application's main thread. Plugins there (JUCE, iPlug2,
//! …) expect their main-thread calls on it, as Apple's frameworks do; work from other threads
//! is sent to it with GCD ([`run`]), and a plugin's request for a main-thread callback is
//! answered there too. Timers and file descriptors are Linux's (the plugins use their own run
//! loop here); plugin windows are the app's (not this crate's) on macOS.

use crate::HostData;
use clap_sys::plugin::clap_plugin;
use std::ffi::{c_int, c_void};
use std::sync::atomic::Ordering;
use std::sync::Mutex;

#[repr(C)]
struct DispatchQueue {
    _private: [u8; 0],
}

extern "C" {
    static _dispatch_main_q: DispatchQueue;
    fn dispatch_sync_f(queue: *const DispatchQueue, context: *mut c_void, work: extern "C" fn(*mut c_void));
    fn dispatch_async_f(queue: *const DispatchQueue, context: *mut c_void, work: extern "C" fn(*mut c_void));
    fn pthread_main_np() -> c_int;
}

fn main_queue() -> *const DispatchQueue {
    unsafe { &_dispatch_main_q as *const DispatchQueue }
}

pub(crate) fn is_main_thread() -> bool {
    unsafe { pthread_main_np() != 0 }
}

/// Runs `f` on the main thread and returns its result (directly if already there). Never from
/// the audio thread, nor while the main thread waits for the calling thread.
pub(crate) fn run<R: Send + 'static, F: FnOnce() -> R + Send + 'static>(f: F) -> R {
    if is_main_thread() {
        return f();
    }
    struct Job<F, R> {
        f: Option<F>,
        result: Option<R>,
    }
    extern "C" fn trampoline<F: FnOnce() -> R, R>(context: *mut c_void) {
        let job = unsafe { &mut *(context as *mut Job<F, R>) };
        if let Some(f) = job.f.take() {
            job.result = Some(f());
        }
    }
    let mut job: Job<F, R> = Job { f: Some(f), result: None };
    unsafe { dispatch_sync_f(main_queue(), &mut job as *mut Job<F, R> as *mut c_void, trampoline::<F, R>) };
    job.result.expect("CLAP main thread job")
}

/// Raw pointers that are only used on the main thread.
pub(crate) struct Send_<T>(pub T);
unsafe impl<T> Send for Send_<T> {}

impl<T: Copy> Send_<T> {
    /// The value (use this in closures, so the whole wrapper is moved, not its field).
    pub fn get(&self) -> T {
        self.0
    }
}

/// The plugins' hosts there are (a callback for one that is gone is dropped).
static HOSTS: Mutex<Vec<usize>> = Mutex::new(Vec::new());

pub(crate) fn register_host(host: *const HostData) {
    HOSTS.lock().unwrap().push(host as usize);
}

pub(crate) fn unregister_host(host: *const HostData) {
    HOSTS.lock().unwrap().retain(|h| *h != host as usize);
}

/// A plugin asked for a main-thread callback (any thread): it gets it there, soon.
pub(crate) fn request_callback(host: *const HostData) {
    extern "C" fn callback(context: *mut c_void) {
        let host = context as *const HostData;
        if !HOSTS.lock().unwrap().contains(&(host as usize)) {
            return;
        }
        unsafe {
            if (*host).callback_requested.swap(false, Ordering::Relaxed) {
                (*host).on_main_thread();
            }
        }
    }
    unsafe { dispatch_async_f(main_queue(), host as *mut c_void, callback) };
}

// --- Plugin windows: embedded into an NSView of the app (CLAP_WINDOW_API_COCOA) ------------

use clap_sys::ext::gui::*;
use clap_sys::host::clap_host;

/// The hosts whose plugin shows its window now.
static OPEN_WINDOWS: Mutex<Vec<usize>> = Mutex::new(Vec::new());

unsafe fn gui_ext(plugin: *const clap_plugin) -> *const clap_plugin_gui {
    (*plugin).get_extension.map_or(std::ptr::null(), |get| get(plugin, CLAP_EXT_GUI.as_ptr())) as *const clap_plugin_gui
}

/// Whether the plugin has a window MasterChain can embed (Cocoa, not floating).
pub(crate) unsafe fn has_gui(plugin: *const clap_plugin) -> bool {
    let gui = gui_ext(plugin);
    !gui.is_null() && (*gui).is_api_supported.is_some_and(|s| s(plugin, CLAP_WINDOW_API_COCOA.as_ptr(), false))
}

/// A floating window of its own: not used on macOS (the app embeds the plugin's view).
pub(crate) unsafe fn open_gui(_plugin: *const clap_plugin, _host: *const HostData, _title: &str) -> Result<(), String> {
    Err("On macOS a CLAP plugin's window is embedded into a view of the app.".into())
}

/// Puts the plugin's window into `parent` (an NSView) and shows it; returns its size in points.
pub(crate) unsafe fn open_gui_in(plugin: *const clap_plugin, host: *const HostData, parent: *mut c_void) -> Result<(u32, u32), String> {
    if OPEN_WINDOWS.lock().unwrap().contains(&(host as usize)) {
        close_gui(plugin, host);
    }
    let gui = gui_ext(plugin);
    let Some(g) = gui.as_ref() else { return Err("The plugin has no window.".into()) };
    let api = CLAP_WINDOW_API_COCOA.as_ptr();
    if !g.create.is_some_and(|create| create(plugin, api, false)) {
        return Err("The plugin's window couldn't be made.".into());
    }
    let (mut width, mut height) = (400u32, 300u32);
    if let Some(get) = g.get_size {
        get(plugin, &mut width, &mut height);
    }
    let window = clap_window { api, specific: clap_window_handle { cocoa: parent } };
    if !g.set_parent.is_some_and(|set| set(plugin, &window)) {
        if let Some(destroy) = g.destroy {
            destroy(plugin);
        }
        return Err("The plugin's window couldn't be put into the window.".into());
    }
    if let Some(show) = g.show {
        show(plugin);
    }
    (*host).gui_closed.store(false, Ordering::Relaxed);
    OPEN_WINDOWS.lock().unwrap().push(host as usize);
    Ok((width.max(1), height.max(1)))
}

/// Closes the plugin's window (main thread).
pub(crate) unsafe fn close_gui(plugin: *const clap_plugin, host: *const HostData) {
    let was_open = {
        let mut open = OPEN_WINDOWS.lock().unwrap();
        let before = open.len();
        open.retain(|h| *h != host as usize);
        open.len() != before
    };
    if !was_open {
        return;
    }
    if let Some(g) = gui_ext(plugin).as_ref() {
        if let Some(hide) = g.hide {
            hide(plugin);
        }
        if let Some(destroy) = g.destroy {
            destroy(plugin);
        }
    }
}

pub(crate) fn gui_open(host: *const HostData) -> bool {
    OPEN_WINDOWS.lock().unwrap().contains(&(host as usize))
}

/// Whether the user may resize the plugin's window.
pub(crate) unsafe fn gui_can_resize(plugin: *const clap_plugin) -> bool {
    gui_ext(plugin).as_ref().and_then(|g| g.can_resize).is_some_and(|can| can(plugin))
}

/// Asks the plugin to take this size (adjusted to what it can be first); returns the size it
/// took, or None.
pub(crate) unsafe fn set_gui_size(plugin: *const clap_plugin, width: u32, height: u32) -> Option<(u32, u32)> {
    let g = gui_ext(plugin).as_ref()?;
    let (mut w, mut h) = (width, height);
    if let Some(adjust) = g.adjust_size {
        adjust(plugin, &mut w, &mut h);
    }
    g.set_size.is_some_and(|set| set(plugin, w, h)).then_some((w, h))
}

unsafe fn host_data(host: *const clap_host) -> *const HostData {
    (*host).host_data as *const HostData
}

unsafe extern "C" fn resize_hints_changed(_: *const clap_host) {}
unsafe extern "C" fn request_resize(host: *const clap_host, width: u32, height: u32) -> bool {
    // Taken by the app's window (it resizes, then sets the size).
    (*host_data(host)).resize_request.store(((width as u64) << 32) | height as u64, Ordering::Relaxed);
    true
}
unsafe extern "C" fn request_show(_: *const clap_host) -> bool {
    false
}
unsafe extern "C" fn request_hide(_: *const clap_host) -> bool {
    false
}
unsafe extern "C" fn closed(host: *const clap_host, _was_destroyed: bool) {
    (*host_data(host)).gui_closed.store(true, Ordering::Relaxed);
}

pub(crate) static HOST_GUI: clap_host_gui = clap_host_gui {
    resize_hints_changed: Some(resize_hints_changed),
    request_resize: Some(request_resize),
    request_show: Some(request_show),
    request_hide: Some(request_hide),
    closed: Some(closed),
};
