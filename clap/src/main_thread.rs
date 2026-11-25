//! The CLAP main thread: every call a plugin expects on its "main thread" (creating it,
//! its window, timers, file descriptors, saving state, destroying it) happens here, in one
//! thread with an event loop – as plugins on Linux (DPF, JUCE, …) need it.
//!
//! Work from other threads is sent here with [`run`]. The loop waits (poll) on a wake-up pipe,
//! the file descriptors plugins registered and the X11 connection of the plugin windows, and
//! fires the plugins' timers.

use crate::HostData;
use clap_sys::ext::gui::*;
use clap_sys::ext::posix_fd_support::*;
use clap_sys::ext::timer_support::*;
use clap_sys::host::clap_host;
use clap_sys::id::clap_id;
use clap_sys::plugin::clap_plugin;
use std::cell::RefCell;
use std::ffi::{c_char, CString};
use std::sync::atomic::Ordering;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

type Job = Box<dyn FnOnce() + Send>;

struct Handle {
    jobs: Mutex<Sender<Job>>,
    wake: i32,
    thread: std::thread::ThreadId,
}

static MAIN: OnceLock<Handle> = OnceLock::new();

fn handle() -> &'static Handle {
    MAIN.get_or_init(|| {
        let mut fds = [0i32; 2];
        unsafe {
            libc::pipe2(fds.as_mut_ptr(), libc::O_NONBLOCK | libc::O_CLOEXEC);
        }
        let (tx, rx) = channel::<Job>();
        let (id_tx, id_rx) = channel();
        let wake_read = fds[0];
        std::thread::Builder::new()
            .name("clap-main".into())
            .spawn(move || {
                let _ = id_tx.send(std::thread::current().id());
                event_loop(rx, wake_read);
            })
            .expect("CLAP main thread");
        Handle { jobs: Mutex::new(tx), wake: fds[1], thread: id_rx.recv().expect("CLAP main thread id") }
    })
}

pub(crate) fn is_main_thread() -> bool {
    MAIN.get().is_some_and(|h| h.thread == std::thread::current().id())
}

/// Runs `f` on the main thread and returns its result (directly if already there).
pub(crate) fn run<R: Send + 'static>(f: impl FnOnce() -> R + Send + 'static) -> R {
    if is_main_thread() {
        return f();
    }
    let h = handle();
    let (tx, rx) = channel();
    let job: Job = Box::new(move || {
        let _ = tx.send(f());
    });
    h.jobs.lock().unwrap().send(job).expect("CLAP main thread gone");
    unsafe {
        libc::write(h.wake, [1u8].as_ptr() as *const _, 1);
    }
    rx.recv().expect("CLAP main thread job")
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

// --- State of the loop (main thread only) --------------------------------------------------

struct Timer {
    id: clap_id,
    period: Duration,
    next: Instant,
    host: *const HostData,
}

struct Fd {
    fd: i32,
    flags: clap_posix_fd_flags,
    host: *const HostData,
}

/// A plugin window: our X11 window with the plugin's GUI inside, or the plugin's own
/// (floating) window.
pub(crate) struct Window {
    pub host: *const HostData,
    x11: Option<u64>,
    pub closed: bool,
}

#[derive(Default)]
struct State {
    timers: Vec<Timer>,
    fds: Vec<Fd>,
    hosts: Vec<*const HostData>,
    windows: Vec<Window>,
    next_timer: clap_id,
    x11: Option<X11>,
}

thread_local! {
    static STATE: RefCell<State> = RefCell::new(State::default());
}

pub(crate) fn register_host(host: *const HostData) {
    STATE.with(|s| s.borrow_mut().hosts.push(host));
}

pub(crate) fn unregister_host(host: *const HostData) {
    STATE.with(|s| {
        let mut s = s.borrow_mut();
        s.hosts.retain(|h| *h != host);
        s.timers.retain(|t| t.host != host);
        s.fds.retain(|f| f.host != host);
    });
}

// --- Host extensions plugins call (on the main thread) -------------------------------------

unsafe fn data(host: *const clap_host) -> *const HostData {
    (*host).host_data as *const HostData
}

unsafe extern "C" fn register_timer(host: *const clap_host, period_ms: u32, id: *mut clap_id) -> bool {
    let host = data(host);
    STATE.with(|s| {
        let mut s = s.borrow_mut();
        s.next_timer += 1;
        let timer = s.next_timer;
        let period = Duration::from_millis(period_ms.max(5) as u64);
        s.timers.push(Timer { id: timer, period, next: Instant::now() + period, host });
        *id = timer;
    });
    true
}

unsafe extern "C" fn unregister_timer(host: *const clap_host, id: clap_id) -> bool {
    let host = data(host);
    STATE.with(|s| s.borrow_mut().timers.retain(|t| !(t.id == id && t.host == host)));
    true
}

unsafe extern "C" fn register_fd(host: *const clap_host, fd: i32, flags: clap_posix_fd_flags) -> bool {
    let host = data(host);
    STATE.with(|s| s.borrow_mut().fds.push(Fd { fd, flags, host }));
    true
}

unsafe extern "C" fn modify_fd(host: *const clap_host, fd: i32, flags: clap_posix_fd_flags) -> bool {
    let host = data(host);
    STATE.with(|s| {
        for f in s.borrow_mut().fds.iter_mut().filter(|f| f.fd == fd && f.host == host) {
            f.flags = flags;
        }
    });
    true
}

unsafe extern "C" fn unregister_fd(host: *const clap_host, fd: i32) -> bool {
    let host = data(host);
    STATE.with(|s| s.borrow_mut().fds.retain(|f| !(f.fd == fd && f.host == host)));
    true
}

unsafe extern "C" fn gui_resize_hints_changed(_: *const clap_host) {}

unsafe extern "C" fn gui_request_resize(host: *const clap_host, width: u32, height: u32) -> bool {
    let host = data(host);
    STATE.with(|s| {
        let s = s.borrow();
        if let (Some(x11), Some(window)) = (&s.x11, s.windows.iter().find(|w| w.host == host).and_then(|w| w.x11)) {
            x11.resize(window, width, height);
        }
    });
    true
}

unsafe extern "C" fn gui_request_show(_: *const clap_host) -> bool {
    true
}

unsafe extern "C" fn gui_request_hide(_: *const clap_host) -> bool {
    true
}

unsafe extern "C" fn gui_closed(host: *const clap_host, _was_destroyed: bool) {
    let host = data(host);
    STATE.with(|s| {
        for w in s.borrow_mut().windows.iter_mut().filter(|w| w.host == host) {
            w.closed = true;
        }
    });
}

pub(crate) static TIMER_SUPPORT: clap_host_timer_support =
    clap_host_timer_support { register_timer: Some(register_timer), unregister_timer: Some(unregister_timer) };
pub(crate) static POSIX_FD_SUPPORT: clap_host_posix_fd_support =
    clap_host_posix_fd_support { register_fd: Some(register_fd), modify_fd: Some(modify_fd), unregister_fd: Some(unregister_fd) };
pub(crate) static HOST_GUI: clap_host_gui = clap_host_gui {
    resize_hints_changed: Some(gui_resize_hints_changed),
    request_resize: Some(gui_request_resize),
    request_show: Some(gui_request_show),
    request_hide: Some(gui_request_hide),
    closed: Some(gui_closed),
};

// --- Plugin windows ----------------------------------------------------------------------

/// The X11 connection for the windows plugin GUIs are put into.
struct X11 {
    xlib: x11_dl::xlib::Xlib,
    display: *mut x11_dl::xlib::Display,
    delete: u64,
}

impl X11 {
    fn open() -> Result<Self, String> {
        let xlib = x11_dl::xlib::Xlib::open().map_err(|e| format!("X11 isn't available: {e}"))?;
        unsafe {
            let display = (xlib.XOpenDisplay)(std::ptr::null());
            if display.is_null() {
                return Err("No X11 display for plugin windows (DISPLAY isn't set for the background service).".into());
            }
            let name = CString::new("WM_DELETE_WINDOW").unwrap();
            let delete = (xlib.XInternAtom)(display, name.as_ptr(), 0);
            Ok(Self { xlib, display, delete })
        }
    }

    fn create(&self, title: &str, width: u32, height: u32) -> u64 {
        unsafe {
            let root = (self.xlib.XDefaultRootWindow)(self.display);
            let window = (self.xlib.XCreateSimpleWindow)(self.display, root, 0, 0, width.max(50), height.max(50), 0, 0, 0);
            let name = CString::new(title).unwrap_or_default();
            (self.xlib.XStoreName)(self.display, window, name.as_ptr() as *mut c_char);
            let mut delete = self.delete;
            (self.xlib.XSetWMProtocols)(self.display, window, &mut delete, 1);
            (self.xlib.XSelectInput)(self.display, window, x11_dl::xlib::StructureNotifyMask);
            window
        }
    }

    fn show(&self, window: u64) {
        unsafe {
            (self.xlib.XMapRaised)(self.display, window);
            (self.xlib.XFlush)(self.display);
        }
    }

    fn resize(&self, window: u64, width: u32, height: u32) {
        unsafe {
            (self.xlib.XResizeWindow)(self.display, window, width.max(50), height.max(50));
            (self.xlib.XFlush)(self.display);
        }
    }

    fn destroy(&self, window: u64) {
        unsafe {
            (self.xlib.XDestroyWindow)(self.display, window);
            (self.xlib.XFlush)(self.display);
        }
    }

    fn fd(&self) -> i32 {
        unsafe { (self.xlib.XConnectionNumber)(self.display) }
    }

    /// Windows the user closed; (window, new size) of windows resized.
    fn events(&self) -> (Vec<u64>, Vec<(u64, u32, u32)>) {
        let (mut closed, mut resized) = (Vec::new(), Vec::new());
        unsafe {
            while (self.xlib.XPending)(self.display) > 0 {
                let mut event: x11_dl::xlib::XEvent = std::mem::zeroed();
                (self.xlib.XNextEvent)(self.display, &mut event);
                match event.get_type() {
                    x11_dl::xlib::ClientMessage if event.client_message.data.get_long(0) as u64 == self.delete => {
                        closed.push(event.client_message.window);
                    }
                    x11_dl::xlib::ConfigureNotify => {
                        let c = event.configure;
                        resized.push((c.window, c.width as u32, c.height as u32));
                    }
                    _ => {}
                }
            }
        }
        (closed, resized)
    }
}

unsafe fn gui_ext(plugin: *const clap_plugin) -> *const clap_plugin_gui {
    match (*plugin).get_extension {
        Some(get) => get(plugin, CLAP_EXT_GUI.as_ptr()) as *const clap_plugin_gui,
        None => std::ptr::null(),
    }
}

/// Whether the plugin has a window (main thread).
pub(crate) unsafe fn has_gui(plugin: *const clap_plugin) -> bool {
    let gui = gui_ext(plugin);
    !gui.is_null() && (*gui).is_api_supported.is_some_and(|s| s(plugin, CLAP_WINDOW_API_X11.as_ptr(), false) || s(plugin, CLAP_WINDOW_API_X11.as_ptr(), true))
}

/// Opens the plugin's window (main thread): put into a window of ours, or its own.
pub(crate) unsafe fn open_gui(plugin: *const clap_plugin, host: *const HostData, title: &str) -> Result<(), String> {
    if STATE.with(|s| s.borrow().windows.iter().any(|w| w.host == host && !w.closed)) {
        return Ok(());
    }
    let gui = gui_ext(plugin);
    if gui.is_null() {
        return Err("This plugin has no window.".into());
    }
    let g = &*gui;
    let api = CLAP_WINDOW_API_X11.as_ptr();
    let embedded = g.is_api_supported.is_some_and(|s| s(plugin, api, false));
    if !embedded && !g.is_api_supported.is_some_and(|s| s(plugin, api, true)) {
        return Err("The plugin's window isn't an X11 window.".into());
    }
    if !g.create.is_some_and(|c| c(plugin, api, !embedded)) {
        return Err("The plugin's window couldn't be made.".into());
    }
    let title_c = CString::new(title).unwrap_or_default();
    let mut window = Window { host, x11: None, closed: false };
    if embedded {
        let x11 = STATE.with(|s| s.borrow_mut().x11.take()).map(Ok).unwrap_or_else(X11::open);
        let x11 = match x11 {
            Ok(x) => x,
            Err(e) => {
                if let Some(destroy) = g.destroy {
                    destroy(plugin);
                }
                return Err(e);
            }
        };
        let (mut width, mut height) = (400u32, 300u32);
        if let Some(get) = g.get_size {
            get(plugin, &mut width, &mut height);
        }
        let id = x11.create(title, width, height);
        let parent = clap_window { api, specific: clap_window_handle { x11: id } };
        if !g.set_parent.is_some_and(|p| p(plugin, &parent)) {
            x11.destroy(id);
            STATE.with(|s| s.borrow_mut().x11 = Some(x11));
            if let Some(destroy) = g.destroy {
                destroy(plugin);
            }
            return Err("The plugin's window couldn't be put into a window.".into());
        }
        x11.show(id);
        STATE.with(|s| s.borrow_mut().x11 = Some(x11));
        window.x11 = Some(id);
    } else if let Some(suggest) = g.suggest_title {
        suggest(plugin, title_c.as_ptr());
    }
    if let Some(show) = g.show {
        show(plugin);
    }
    STATE.with(|s| s.borrow_mut().windows.push(window));
    Ok(())
}

/// Closes the plugin's window (main thread).
pub(crate) unsafe fn close_gui(plugin: *const clap_plugin, host: *const HostData) {
    let windows: Vec<Window> = STATE.with(|s| {
        let mut s = s.borrow_mut();
        let (mine, others) = std::mem::take(&mut s.windows).into_iter().partition(|w| w.host == host);
        s.windows = others;
        mine
    });
    if windows.is_empty() {
        return;
    }
    let gui = gui_ext(plugin);
    if !gui.is_null() {
        if let Some(hide) = (*gui).hide {
            hide(plugin);
        }
        if let Some(destroy) = (*gui).destroy {
            destroy(plugin);
        }
    }
    STATE.with(|s| {
        if let Some(x11) = &s.borrow().x11 {
            for w in &windows {
                if let Some(id) = w.x11 {
                    x11.destroy(id);
                }
            }
        }
    });
}

pub(crate) fn gui_open(host: *const HostData) -> bool {
    STATE.with(|s| s.borrow().windows.iter().any(|w| w.host == host && !w.closed))
}

// --- The loop ----------------------------------------------------------------------------

fn event_loop(jobs: Receiver<Job>, wake: i32) {
    loop {
        // What to wait for: the wake-up pipe, plugins' file descriptors, the X11 connection.
        let (mut pollfds, timeout) = STATE.with(|s| {
            let s = s.borrow();
            let mut fds = vec![libc::pollfd { fd: wake, events: libc::POLLIN, revents: 0 }];
            for f in &s.fds {
                let mut events = 0;
                if f.flags & CLAP_POSIX_FD_READ != 0 {
                    events |= libc::POLLIN;
                }
                if f.flags & CLAP_POSIX_FD_WRITE != 0 {
                    events |= libc::POLLOUT;
                }
                fds.push(libc::pollfd { fd: f.fd, events, revents: 0 });
            }
            if let Some(x11) = &s.x11 {
                fds.push(libc::pollfd { fd: x11.fd(), events: libc::POLLIN, revents: 0 });
            }
            let now = Instant::now();
            let next = s.timers.iter().map(|t| t.next.saturating_duration_since(now)).min().unwrap_or(Duration::from_millis(50));
            (fds, next.min(Duration::from_millis(50)).as_millis() as i32)
        });
        unsafe {
            libc::poll(pollfds.as_mut_ptr(), pollfds.len() as libc::nfds_t, timeout);
        }
        // Jobs from other threads.
        let mut buffer = [0u8; 64];
        while unsafe { libc::read(wake, buffer.as_mut_ptr() as *mut _, buffer.len()) } > 0 {}
        while let Ok(job) = jobs.try_recv() {
            job();
        }
        // Plugins' file descriptors.
        let ready: Vec<(i32, clap_posix_fd_flags, *const HostData)> = STATE.with(|s| {
            let s = s.borrow();
            pollfds
                .iter()
                .filter(|p| p.revents != 0)
                .filter_map(|p| {
                    let f = s.fds.iter().find(|f| f.fd == p.fd)?;
                    let mut flags = 0;
                    if p.revents & libc::POLLIN != 0 {
                        flags |= CLAP_POSIX_FD_READ;
                    }
                    if p.revents & libc::POLLOUT != 0 {
                        flags |= CLAP_POSIX_FD_WRITE;
                    }
                    if p.revents & (libc::POLLERR | libc::POLLHUP) != 0 {
                        flags |= CLAP_POSIX_FD_ERROR;
                    }
                    Some((f.fd, flags, f.host))
                })
                .collect()
        });
        for (fd, flags, host) in ready {
            unsafe { (*host).on_fd(fd, flags) };
        }
        // Timers that are due.
        let now = Instant::now();
        let due: Vec<(clap_id, *const HostData)> = STATE.with(|s| {
            let mut s = s.borrow_mut();
            s.timers
                .iter_mut()
                .filter(|t| t.next <= now)
                .map(|t| {
                    t.next = now + t.period;
                    (t.id, t.host)
                })
                .collect()
        });
        for (id, host) in due {
            // The timer may have been removed by an earlier callback in this round.
            if STATE.with(|s| s.borrow().timers.iter().any(|t| t.id == id && t.host == host)) {
                unsafe { (*host).on_timer(id) };
            }
        }
        // Plugins that asked for a main-thread callback.
        let hosts: Vec<*const HostData> = STATE.with(|s| s.borrow().hosts.clone());
        for host in hosts {
            unsafe {
                if (*host).callback_requested.swap(false, Ordering::Relaxed) {
                    (*host).on_main_thread();
                }
            }
        }
        // Our plugin windows: closed or resized by the user.
        let (closed, resized) = STATE.with(|s| s.borrow().x11.as_ref().map(|x| x.events()).unwrap_or_default());
        for window in closed {
            let host = STATE.with(|s| s.borrow().windows.iter().find(|w| w.x11 == Some(window)).map(|w| w.host));
            if let Some(host) = host {
                unsafe { close_gui((*host).plugin.get(), host) };
            }
        }
        for (window, width, height) in resized {
            let host = STATE.with(|s| s.borrow().windows.iter().find(|w| w.x11 == Some(window)).map(|w| w.host));
            if let Some(host) = host {
                unsafe {
                    let plugin = (*host).plugin.get();
                    let gui = gui_ext(plugin);
                    if !gui.is_null() && (*gui).can_resize.is_some_and(|c| c(plugin)) {
                        let (mut w, mut h) = (width, height);
                        if let Some(adjust) = (*gui).adjust_size {
                            adjust(plugin, &mut w, &mut h);
                        }
                        if let Some(set) = (*gui).set_size {
                            set(plugin, w, h);
                        }
                    }
                }
            }
        }
        // Windows the plugin closed itself (floating ones).
        let gone: Vec<*const HostData> = STATE.with(|s| s.borrow().windows.iter().filter(|w| w.closed).map(|w| w.host).collect());
        for host in gone {
            unsafe { close_gui((*host).plugin.get(), host) };
        }
    }
}
