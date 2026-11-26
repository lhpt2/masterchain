//! Linux (and other X11 systems): plugins' timers and file descriptors, and plugin windows –
//! the plugin's GUI put into an X11 window of ours, or its own (floating) window. All of it lives
//! on the CLAP main thread and is served by its loop (`main_thread`).

use crate::{with_instance, GuiFlags};
use clack_extensions::gui::{GuiApiType, GuiConfiguration, GuiSize, PluginGui, Window as ClapWindow};
use clack_extensions::posix_fd::{FdFlags, PluginPosixFd};
use clack_extensions::timer::{PluginTimer, TimerId};
use std::cell::RefCell;
use std::ffi::{c_char, CString};
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};

struct Timer {
    key: u64,
    index: usize,
    id: u32,
    period: Duration,
    next: Instant,
}

struct Fd {
    key: u64,
    index: usize,
    fd: i32,
    flags: FdFlags,
}

/// A plugin window (of a plugin's first instance): ours with the GUI inside, or its own.
struct Window {
    key: u64,
    x11: Option<u64>,
    flags: Arc<GuiFlags>,
}

#[derive(Default)]
struct State {
    timers: Vec<Timer>,
    fds: Vec<Fd>,
    windows: Vec<Window>,
    next_timer: u32,
    x11: Option<X11>,
}

thread_local! {
    /// Main thread only.
    static STATE: RefCell<State> = RefCell::new(State::default());
}

// --- What plugins ask for ----------------------------------------------------------------

pub(crate) fn register_timer(key: u64, index: usize, period_ms: u32) -> u32 {
    STATE.with(|s| {
        let mut s = s.borrow_mut();
        s.next_timer += 1;
        let id = s.next_timer;
        let period = Duration::from_millis(period_ms.max(5) as u64);
        s.timers.push(Timer { key, index, id, period, next: Instant::now() + period });
        id
    })
}

pub(crate) fn unregister_timer(key: u64, index: usize, id: u32) {
    STATE.with(|s| s.borrow_mut().timers.retain(|t| !(t.id == id && t.key == key && t.index == index)));
}

pub(crate) fn register_fd(key: u64, index: usize, fd: i32, flags: FdFlags) {
    STATE.with(|s| s.borrow_mut().fds.push(Fd { key, index, fd, flags }));
}

pub(crate) fn modify_fd(key: u64, index: usize, fd: i32, flags: FdFlags) {
    STATE.with(|s| {
        for f in s.borrow_mut().fds.iter_mut().filter(|f| f.fd == fd && f.key == key && f.index == index) {
            f.flags = flags;
        }
    });
}

pub(crate) fn unregister_fd(key: u64, index: usize, fd: i32) {
    STATE.with(|s| s.borrow_mut().fds.retain(|f| !(f.fd == fd && f.key == key && f.index == index)));
}

/// A plugin is gone: its timers and file descriptors too (its window is closed before).
pub(crate) fn forget(key: u64) {
    STATE.with(|s| {
        let mut s = s.borrow_mut();
        s.timers.retain(|t| t.key != key);
        s.fds.retain(|f| f.key != key);
    });
}

// --- The loop's part ---------------------------------------------------------------------

/// The file descriptors to wait on (the wake-up pipe first) and how long at most (ms).
pub(crate) fn poll_set(wake: i32) -> (Vec<libc::pollfd>, i32) {
    STATE.with(|s| {
        let s = s.borrow();
        let mut fds = vec![libc::pollfd { fd: wake, events: libc::POLLIN, revents: 0 }];
        for f in &s.fds {
            let mut events = 0;
            if f.flags.contains(FdFlags::READ) {
                events |= libc::POLLIN;
            }
            if f.flags.contains(FdFlags::WRITE) {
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
    })
}

/// After waiting: ready file descriptors, due timers, our windows' events, resize requests.
pub(crate) fn after_poll(polled: &[libc::pollfd]) {
    // Plugins' file descriptors.
    let ready: Vec<(u64, usize, i32, FdFlags)> = STATE.with(|s| {
        let s = s.borrow();
        polled
            .iter()
            .filter(|p| p.revents != 0)
            .filter_map(|p| {
                let f = s.fds.iter().find(|f| f.fd == p.fd)?;
                let mut flags = FdFlags::empty();
                if p.revents & libc::POLLIN != 0 {
                    flags |= FdFlags::READ;
                }
                if p.revents & libc::POLLOUT != 0 {
                    flags |= FdFlags::WRITE;
                }
                if p.revents & (libc::POLLERR | libc::POLLHUP) != 0 {
                    flags |= FdFlags::ERROR;
                }
                Some((f.key, f.index, f.fd, flags))
            })
            .collect()
    });
    for (key, index, fd, flags) in ready {
        with_instance(key, index, |instance| {
            let handle = instance.plugin_handle();
            if let Some(ext) = handle.get_extension::<PluginPosixFd>() {
                ext.on_fd(&handle, fd, flags);
            }
        });
    }
    // Timers that are due.
    let now = Instant::now();
    let due: Vec<(u64, usize, u32)> = STATE.with(|s| {
        let mut s = s.borrow_mut();
        s.timers
            .iter_mut()
            .filter(|t| t.next <= now)
            .map(|t| {
                t.next = now + t.period;
                (t.key, t.index, t.id)
            })
            .collect()
    });
    for (key, index, id) in due {
        // It may have been removed by an earlier callback in this round.
        if STATE.with(|s| s.borrow().timers.iter().any(|t| t.id == id && t.key == key)) {
            with_instance(key, index, |instance| {
                let handle = instance.plugin_handle();
                if let Some(ext) = handle.get_extension::<PluginTimer>() {
                    ext.on_timer(&handle, TimerId(id));
                }
            });
        }
    }
    // Our windows: closed or resized by the user.
    let (closed, resized) = STATE.with(|s| s.borrow().x11.as_ref().map(|x| x.events()).unwrap_or_default());
    for window in closed {
        if let Some(key) = window_key(|w| w.x11 == Some(window)) {
            close_gui(key);
        }
    }
    for (window, width, height) in resized {
        if let Some(key) = window_key(|w| w.x11 == Some(window)) {
            with_instance(key, 0, |instance| {
                let handle = instance.plugin_handle();
                if let Some(gui) = handle.get_extension::<PluginGui>() {
                    if gui.can_resize(&handle) {
                        let size = GuiSize { width, height };
                        let size = gui.adjust_size(&handle, size).unwrap_or(size);
                        let _ = gui.set_size(&handle, size);
                    }
                }
            });
        }
    }
    // The plugins' own requests: a size for our window; closed (floating windows).
    let requests: Vec<(u64, Option<u64>, u64, bool)> = STATE.with(|s| {
        s.borrow()
            .windows
            .iter()
            .map(|w| (w.key, w.x11, w.flags.resize_request.swap(0, Ordering::Relaxed), w.flags.closed.load(Ordering::Relaxed)))
            .collect()
    });
    for (key, x11, size, closed) in requests {
        if closed {
            close_gui(key);
        } else if let (Some(window), true) = (x11, size != 0) {
            STATE.with(|s| {
                if let Some(x) = &s.borrow().x11 {
                    x.resize(window, (size >> 32) as u32, size as u32);
                }
            });
        }
    }
}

fn window_key(matches: impl Fn(&Window) -> bool) -> Option<u64> {
    STATE.with(|s| s.borrow().windows.iter().find(|w| matches(w)).map(|w| w.key))
}

// --- Plugin windows ----------------------------------------------------------------------

pub(crate) fn has_gui(gui: &PluginGui, handle: &clack_host::prelude::PluginMainThreadHandle) -> bool {
    [false, true].into_iter().any(|floating| gui.is_api_supported(handle, GuiConfiguration { api_type: GuiApiType::X11, is_floating: floating }))
}

/// Opens the window of a plugin's first instance (main thread): its GUI put into a window of
/// ours, or its own.
pub(crate) fn open_gui(key: u64, title: &str, flags: Arc<GuiFlags>) -> Result<(), String> {
    if gui_open(key) {
        return Ok(());
    }
    flags.closed.store(false, Ordering::Relaxed);
    flags.resize_request.store(0, Ordering::Relaxed);
    let result = with_instance(key, 0, |instance| -> Result<Option<u64>, String> {
        let handle = instance.plugin_handle();
        let gui = handle.get_extension::<PluginGui>().ok_or("This plugin has no window.")?;
        let embedded = GuiConfiguration { api_type: GuiApiType::X11, is_floating: false };
        let floating = GuiConfiguration { api_type: GuiApiType::X11, is_floating: true };
        let configuration = if gui.is_api_supported(&handle, embedded) {
            embedded
        } else if gui.is_api_supported(&handle, floating) {
            floating
        } else {
            return Err("The plugin's window isn't an X11 window.".into());
        };
        gui.create(&handle, configuration).map_err(|_| "The plugin's window couldn't be made.".to_string())?;
        let mut ours = None;
        if !configuration.is_floating {
            let x11 = match STATE.with(|s| s.borrow_mut().x11.take()).map(Ok).unwrap_or_else(X11::open) {
                Ok(x) => x,
                Err(e) => {
                    gui.destroy(&handle);
                    return Err(e);
                }
            };
            let size = gui.get_size(&handle).unwrap_or(GuiSize { width: 400, height: 300 });
            let id = x11.create(title, size.width, size.height);
            // SAFETY: our window stays until the plugin's GUI is destroyed (`close_gui`).
            if unsafe { gui.set_parent(&handle, ClapWindow::from_x11_handle(id as _)) }.is_err() {
                x11.destroy(id);
                STATE.with(|s| s.borrow_mut().x11 = Some(x11));
                gui.destroy(&handle);
                return Err("The plugin's window couldn't be put into a window.".into());
            }
            x11.show(id);
            STATE.with(|s| s.borrow_mut().x11 = Some(x11));
            ours = Some(id);
        } else {
            let title = CString::new(title).unwrap_or_default();
            gui.suggest_title(&handle, &title);
        }
        let _ = gui.show(&handle);
        Ok(ours)
    })
    .ok_or("The plugin isn't loaded.")??;
    STATE.with(|s| s.borrow_mut().windows.push(Window { key, x11: result, flags }));
    Ok(())
}

/// Closes the window of a plugin's first instance (main thread).
pub(crate) fn close_gui(key: u64) {
    let windows: Vec<Window> = STATE.with(|s| {
        let mut s = s.borrow_mut();
        let (mine, others) = std::mem::take(&mut s.windows).into_iter().partition(|w| w.key == key);
        s.windows = others;
        mine
    });
    if windows.is_empty() {
        return;
    }
    with_instance(key, 0, |instance| {
        let handle = instance.plugin_handle();
        if let Some(gui) = handle.get_extension::<PluginGui>() {
            let _ = gui.hide(&handle);
            gui.destroy(&handle);
        }
    });
    STATE.with(|s| {
        if let Some(x11) = &s.borrow().x11 {
            for id in windows.iter().filter_map(|w| w.x11) {
                x11.destroy(id);
            }
        }
    });
}

pub(crate) fn gui_open(key: u64) -> bool {
    STATE.with(|s| s.borrow().windows.iter().any(|w| w.key == key && !w.flags.closed.load(Ordering::Relaxed)))
}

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
            // It must exist on the server before the plugin uses it on its own connection.
            (self.xlib.XSync)(self.display, 0);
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
            (self.xlib.XSync)(self.display, 0);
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
