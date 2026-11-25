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

// Plugin windows on macOS are the app's business (an NSView it embeds): none here.

pub(crate) unsafe fn has_gui(_plugin: *const clap_plugin) -> bool {
    false
}

pub(crate) unsafe fn open_gui(_plugin: *const clap_plugin, _host: *const HostData, _title: &str) -> Result<(), String> {
    Err("CLAP plugin windows aren't supported on macOS yet.".into())
}

pub(crate) unsafe fn close_gui(_plugin: *const clap_plugin, _host: *const HostData) {}

pub(crate) fn gui_open(_host: *const HostData) -> bool {
    false
}
