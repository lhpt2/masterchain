//! A plugin's own window (LV2 UI), shown in the process of MasterChain's windows while the
//! plugin itself runs in the background service. The UI talks to the plugin only through
//! port values: what it changes is collected ([`PluginUi::take_changes`]) and sent on by the
//! caller; values from elsewhere are passed in ([`PluginUi::set`]).
//!
//! Supported: X11 UIs (shown in a window of their own, made here) and external UIs (KX
//! "external-ui", which make their own window). UIs that need direct access to the plugin
//! instance can't work across processes.

use crate::{ffi, string, World};
use std::collections::HashMap;
use std::ffi::{c_char, c_void, CString};
use std::sync::Mutex;

const X11_UI: &str = "http://lv2plug.in/ns/extensions/ui#X11UI";
const KX_EXTERNAL: &str = "http://kxstudio.sf.net/ns/lv2ext/external-ui#Widget";
const KX_HOST: &str = "http://kxstudio.sf.net/ns/lv2ext/external-ui#Host";
const LV2_EXTERNAL: &str = "http://lv2plug.in/ns/extensions/ui#external";
const UI_PARENT: &str = "http://lv2plug.in/ns/extensions/ui#parent";
const UI_RESIZE: &str = "http://lv2plug.in/ns/extensions/ui#resize";
const UI_IDLE: &str = "http://lv2plug.in/ns/extensions/ui#idleInterface";
const UI_PORT_MAP: &str = "http://lv2plug.in/ns/extensions/ui#portMap";
const URID_MAP: &str = "http://lv2plug.in/ns/ext/urid#map";
const URID_UNMAP: &str = "http://lv2plug.in/ns/ext/urid#unmap";

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum UiKind {
    X11,
    External,
    /// GTK windows: shown by a helper process (see [`crate::ToolkitUi`]).
    Gtk3,
    Gtk2,
}

impl UiKind {
    /// Shown in its own process (a toolkit that can't share the window process).
    pub fn needs_helper(self) -> bool {
        matches!(self, UiKind::Gtk2 | UiKind::Gtk3)
    }
}

/// Features a plugin window may require that MasterChain offers.
const SUPPORTED_UI_FEATURES: &[&str] = &[
    "http://lv2plug.in/ns/ext/urid#map",
    "http://lv2plug.in/ns/ext/urid#unmap",
    "http://lv2plug.in/ns/extensions/ui#parent",
    "http://lv2plug.in/ns/extensions/ui#resize",
    "http://lv2plug.in/ns/extensions/ui#idleInterface",
    "http://lv2plug.in/ns/extensions/ui#portMap",
    "http://lv2plug.in/ns/extensions/ui#makeResident",
    "http://lv2plug.in/ns/extensions/ui#noUserResize",
    "http://lv2plug.in/ns/extensions/ui#fixedSize",
    "http://lv2plug.in/ns/ext/options#options",
    "http://lv2plug.in/ns/lv2core#isLive",
];

/// A plugin's UI as installed.
#[derive(Clone, Debug)]
pub struct UiInfo {
    pub uri: String,
    pub kind: UiKind,
    pub bundle: String,
    pub binary: String,
}

#[repr(C)]
struct Descriptor {
    uri: *const c_char,
    instantiate: unsafe extern "C" fn(
        *const Descriptor,
        *const c_char,
        *const c_char,
        WriteFunction,
        *mut c_void,
        *mut *mut c_void,
        *const *const ffi::LV2_Feature,
    ) -> *mut c_void,
    cleanup: unsafe extern "C" fn(*mut c_void),
    port_event: Option<unsafe extern "C" fn(*mut c_void, u32, u32, u32, *const c_void)>,
    extension_data: Option<unsafe extern "C" fn(*const c_char) -> *const c_void>,
}

type WriteFunction = unsafe extern "C" fn(*mut c_void, u32, u32, u32, *const c_void);

#[repr(C)]
pub(crate) struct IdleInterface {
    pub(crate) idle: unsafe extern "C" fn(*mut c_void) -> i32,
}

#[repr(C)]
struct Resize {
    handle: *mut c_void,
    resize: unsafe extern "C" fn(*mut c_void, i32, i32) -> i32,
}

#[repr(C)]
struct PortMap {
    handle: *mut c_void,
    port_index: unsafe extern "C" fn(*mut c_void, *const c_char) -> u32,
}

#[repr(C)]
struct ExternalHost {
    ui_closed: unsafe extern "C" fn(*mut c_void),
    plugin_human_id: *const c_char,
}

#[repr(C)]
struct ExternalWidget {
    run: unsafe extern "C" fn(*mut ExternalWidget),
    show: unsafe extern "C" fn(*mut ExternalWidget),
    hide: unsafe extern "C" fn(*mut ExternalWidget),
}

/// What the UI and the host share through callbacks.
#[derive(Default)]
struct Shared {
    changes: Mutex<Vec<(u32, f32)>>,
    closed: Mutex<bool>,
    /// Requested size (X11 UIs).
    size: Mutex<Option<(u32, u32)>>,
    symbols: HashMap<String, u32>,
}

unsafe extern "C" fn write_function(controller: *mut c_void, port: u32, size: u32, protocol: u32, buffer: *const c_void) {
    // Protocol 0: a float for a control port. (Atom messages aren't passed on.)
    if controller.is_null() || protocol != 0 || size != 4 || buffer.is_null() {
        return;
    }
    let shared = &*(controller as *const Shared);
    if let Ok(mut changes) = shared.changes.lock() {
        changes.push((port, *(buffer as *const f32)));
    }
}

unsafe extern "C" fn ui_closed(controller: *mut c_void) {
    if !controller.is_null() {
        if let Ok(mut closed) = (*(controller as *const Shared)).closed.lock() {
            *closed = true;
        }
    }
}

unsafe extern "C" fn ui_resize(handle: *mut c_void, width: i32, height: i32) -> i32 {
    if handle.is_null() || width <= 0 || height <= 0 {
        return 1;
    }
    if let Ok(mut size) = (*(handle as *const Shared)).size.lock() {
        *size = Some((width as u32, height as u32));
    }
    0
}

unsafe extern "C" fn port_index(handle: *mut c_void, symbol: *const c_char) -> u32 {
    let shared = &*(handle as *const Shared);
    shared.symbols.get(&string(symbol)).copied().unwrap_or(u32::MAX)
}

/// The native window an X11 UI is put into.
struct X11Window {
    xlib: x11_dl::xlib::Xlib,
    display: *mut x11_dl::xlib::Display,
    window: u64,
    delete: u64,
}

impl X11Window {
    fn open(title: &str, width: u32, height: u32) -> Result<Self, String> {
        let xlib = x11_dl::xlib::Xlib::open().map_err(|e| format!("X11 isn't available: {e}"))?;
        unsafe {
            let display = (xlib.XOpenDisplay)(std::ptr::null());
            if display.is_null() {
                return Err("No X11 display (DISPLAY isn't set).".into());
            }
            let root = (xlib.XDefaultRootWindow)(display);
            let window = (xlib.XCreateSimpleWindow)(display, root, 0, 0, width.max(50), height.max(50), 0, 0, 0);
            let name = CString::new(title).unwrap_or_default();
            (xlib.XStoreName)(display, window, name.as_ptr() as *mut c_char);
            let atom = CString::new("WM_DELETE_WINDOW").unwrap();
            let mut delete = (xlib.XInternAtom)(display, atom.as_ptr(), 0);
            (xlib.XSetWMProtocols)(display, window, &mut delete, 1);
            (xlib.XSelectInput)(display, window, x11_dl::xlib::StructureNotifyMask);
            Ok(Self { xlib, display, window, delete })
        }
    }

    fn show(&self) {
        unsafe {
            (self.xlib.XMapRaised)(self.display, self.window);
            (self.xlib.XFlush)(self.display);
        }
    }

    fn resize(&self, width: u32, height: u32) {
        unsafe {
            (self.xlib.XResizeWindow)(self.display, self.window, width.max(50), height.max(50));
            (self.xlib.XFlush)(self.display);
        }
    }

    /// Size of a window (the UI's).
    fn size_of(&self, window: u64) -> Option<(u32, u32)> {
        unsafe {
            let (mut root, mut x, mut y, mut w, mut h, mut border, mut depth) = (0, 0, 0, 0, 0, 0, 0);
            let ok = (self.xlib.XGetGeometry)(self.display, window, &mut root, &mut x, &mut y, &mut w, &mut h, &mut border, &mut depth);
            (ok != 0 && w > 1 && h > 1).then_some((w, h))
        }
    }

    /// Handles window events; whether the window was closed.
    fn events(&self) -> bool {
        let mut closed = false;
        unsafe {
            while (self.xlib.XPending)(self.display) > 0 {
                let mut event: x11_dl::xlib::XEvent = std::mem::zeroed();
                (self.xlib.XNextEvent)(self.display, &mut event);
                if event.get_type() == x11_dl::xlib::ClientMessage && event.client_message.data.get_long(0) as u64 == self.delete {
                    closed = true;
                }
            }
        }
        closed
    }
}

impl Drop for X11Window {
    fn drop(&mut self) {
        unsafe {
            (self.xlib.XDestroyWindow)(self.display, self.window);
            (self.xlib.XCloseDisplay)(self.display);
        }
    }
}

/// An open plugin UI. Everything happens on the thread that made it.
pub struct PluginUi {
    library: Option<libloading::Library>,
    descriptor: *const Descriptor,
    handle: *mut c_void,
    widget: *mut c_void,
    kind: UiKind,
    shared: Box<Shared>,
    window: Option<X11Window>,
    idle: Option<*const IdleInterface>,
    // Kept alive while the UI runs (it may keep pointers into them).
    _features: Vec<ffi::LV2_Feature>,
    _feature_pointers: Vec<*const ffi::LV2_Feature>,
    _resize: Box<Resize>,
    _port_map: Box<PortMap>,
    _external: Box<ExternalHost>,
    _strings: Vec<CString>,
    _map: Box<ffi::LV2_URID_Map>,
    _unmap: Box<ffi::LV2_URID_Unmap>,
    /// Last value per port sent to the UI (no repeats).
    sent: HashMap<u32, f32>,
}

impl World {
    /// The UI to show for a plugin: an X11 UI if there is one, else an external one.
    pub fn ui_info(&self, plugin_uri: &str) -> Option<UiInfo> {
        unsafe {
            let plugin = self.find(plugin_uri)?;
            let uis = ffi::lilv_plugin_get_uis(plugin);
            if uis.is_null() {
                return None;
            }
            let class = |uri: &str| {
                let c = CString::new(uri).unwrap();
                ffi::lilv_new_uri(self.0.world, c.as_ptr())
            };
            let (x11, kx, external) = (class(X11_UI), class(KX_EXTERNAL), class(LV2_EXTERNAL));
            let (gtk2, gtk3) = (class("http://lv2plug.in/ns/extensions/ui#GtkUI"), class("http://lv2plug.in/ns/extensions/ui#Gtk3UI"));
            let required = class("http://lv2plug.in/ns/lv2core#requiredFeature");
            let mut found: Vec<UiInfo> = Vec::new();
            let mut i = ffi::lilv_uis_begin(uis);
            while !ffi::lilv_uis_is_end(uis, i) {
                let ui = ffi::lilv_uis_get(uis, i);
                let kind = if ffi::lilv_ui_is_a(ui, x11) {
                    Some(UiKind::X11)
                } else if ffi::lilv_ui_is_a(ui, kx) || ffi::lilv_ui_is_a(ui, external) {
                    Some(UiKind::External)
                } else if ffi::lilv_ui_is_a(ui, gtk3) {
                    Some(UiKind::Gtk3)
                } else if ffi::lilv_ui_is_a(ui, gtk2) {
                    Some(UiKind::Gtk2)
                } else {
                    None
                };
                // Only windows whose required features we offer (not, e.g., direct access to
                // the plugin instance, which lives in another process).
                let needs = ffi::lilv_world_find_nodes(self.0.world, ffi::lilv_ui_get_uri(ui), required, std::ptr::null());
                let mut ok = true;
                if !needs.is_null() {
                    let mut n = ffi::lilv_nodes_begin(needs);
                    while !ffi::lilv_nodes_is_end(needs, n) {
                        let feature = string(ffi::lilv_node_as_uri(ffi::lilv_nodes_get(needs, n)));
                        ok &= SUPPORTED_UI_FEATURES.contains(&feature.as_str());
                        n = ffi::lilv_nodes_next(needs, n);
                    }
                    ffi::lilv_nodes_free(needs);
                }
                let kind = kind.filter(|_| ok);
                if let Some(kind) = kind {
                    let path = |node: *const ffi::LilvNode| {
                        let p = ffi::lilv_file_uri_parse(ffi::lilv_node_as_uri(node), std::ptr::null_mut());
                        let s = string(p);
                        ffi::lilv_free(p as *mut c_void);
                        s
                    };
                    found.push(UiInfo {
                        uri: string(ffi::lilv_node_as_uri(ffi::lilv_ui_get_uri(ui))),
                        kind,
                        bundle: path(ffi::lilv_ui_get_bundle_uri(ui)),
                        binary: path(ffi::lilv_ui_get_binary_uri(ui)),
                    });
                }
                i = ffi::lilv_uis_next(uis, i);
            }
            for node in [x11, kx, external, gtk2, gtk3, required] {
                ffi::lilv_node_free(node);
            }
            ffi::lilv_uis_free(uis);
            // X11 and external first (in the window process), then GTK 3, then GTK 2.
            found.sort_by_key(|u| match u.kind {
                UiKind::X11 => 0,
                UiKind::External => 1,
                UiKind::Gtk3 => 2,
                UiKind::Gtk2 => 3,
            });
            found.into_iter().next()
        }
    }

    /// Port index by symbol for all ports of a plugin.
    pub fn port_symbols(&self, plugin_uri: &str) -> HashMap<String, u32> {
        unsafe {
            let Some(plugin) = self.find(plugin_uri) else { return HashMap::new() };
            (0..ffi::lilv_plugin_get_num_ports(plugin))
                .map(|i| (string(ffi::lilv_node_as_string(ffi::lilv_port_get_symbol(plugin, ffi::lilv_plugin_get_port_by_index(plugin, i)))), i))
                .collect()
        }
    }

    /// Opens a plugin's UI (see [`World::ui_info`]); `title` names its window.
    pub fn open_ui(&self, plugin_uri: &str, title: &str) -> Result<PluginUi, String> {
        let info = self.ui_info(plugin_uri).ok_or("This plugin has no window MasterChain can show.")?;
        if info.kind.needs_helper() {
            return Err("This plugin's window is shown by a helper process (masterchain lv2-ui).".into());
        }
        unsafe { PluginUi::open(self, plugin_uri, &info, title) }
    }
}

impl PluginUi {
    unsafe fn open(world: &World, plugin_uri: &str, info: &UiInfo, title: &str) -> Result<Self, String> {
        let library = libloading::Library::new(&info.binary).map_err(|e| format!("The plugin window couldn't be loaded: {e}"))?;
        let entry: libloading::Symbol<unsafe extern "C" fn(u32) -> *const Descriptor> =
            library.get(b"lv2ui_descriptor").map_err(|e| format!("Not an LV2 UI: {e}"))?;
        let mut descriptor = std::ptr::null();
        for index in 0.. {
            let d = entry(index);
            if d.is_null() {
                break;
            }
            if string((*d).uri) == info.uri {
                descriptor = d;
                break;
            }
        }
        if descriptor.is_null() {
            return Err("The plugin window isn't in its library.".into());
        }

        let shared = Box::new(Shared { symbols: world.port_symbols(plugin_uri), ..Default::default() });
        let shared_ptr = &*shared as *const Shared as *mut c_void;
        let window = match info.kind {
            UiKind::X11 => Some(X11Window::open(title, 400, 300)?),
            UiKind::External => None,
            UiKind::Gtk2 | UiKind::Gtk3 => return Err("A GTK window is shown by a helper process.".into()),
        };
        let strings: Vec<CString> = [URID_MAP, URID_UNMAP, UI_RESIZE, UI_PORT_MAP, UI_IDLE, UI_PARENT, KX_HOST, LV2_EXTERNAL, title]
            .iter()
            .map(|s| CString::new(*s).unwrap_or_default())
            .collect();
        let urids = &*world.0.urids as *const crate::Urids as *mut c_void;
        let map = Box::new(ffi::LV2_URID_Map { handle: urids, map: crate::urid_map });
        let unmap = Box::new(ffi::LV2_URID_Unmap { handle: urids, unmap: crate::urid_unmap });
        let resize = Box::new(Resize { handle: shared_ptr, resize: ui_resize });
        let port_map = Box::new(PortMap { handle: shared_ptr, port_index });
        let external = Box::new(ExternalHost { ui_closed, plugin_human_id: strings[8].as_ptr() });
        let mut features = vec![
            ffi::LV2_Feature { uri: strings[0].as_ptr(), data: &*map as *const _ as *mut c_void },
            ffi::LV2_Feature { uri: strings[1].as_ptr(), data: &*unmap as *const _ as *mut c_void },
            ffi::LV2_Feature { uri: strings[2].as_ptr(), data: &*resize as *const _ as *mut c_void },
            ffi::LV2_Feature { uri: strings[3].as_ptr(), data: &*port_map as *const _ as *mut c_void },
            ffi::LV2_Feature { uri: strings[4].as_ptr(), data: std::ptr::null_mut() },
        ];
        match &window {
            Some(w) => features.push(ffi::LV2_Feature { uri: strings[5].as_ptr(), data: w.window as *mut c_void }),
            None => {
                features.push(ffi::LV2_Feature { uri: strings[6].as_ptr(), data: &*external as *const _ as *mut c_void });
                features.push(ffi::LV2_Feature { uri: strings[7].as_ptr(), data: &*external as *const _ as *mut c_void });
            }
        }
        let mut pointers: Vec<*const ffi::LV2_Feature> = features.iter().map(|f| f as *const _).collect();
        pointers.push(std::ptr::null());

        let plugin = CString::new(plugin_uri).unwrap_or_default();
        let bundle = CString::new(format!("{}/", info.bundle.trim_end_matches('/'))).unwrap_or_default();
        let mut widget: *mut c_void = std::ptr::null_mut();
        let handle = ((*descriptor).instantiate)(descriptor, plugin.as_ptr(), bundle.as_ptr(), write_function, shared_ptr, &mut widget, pointers.as_ptr());
        if handle.is_null() {
            return Err("The plugin window couldn't be opened (it may need direct access to the plugin, which MasterChain can't give across processes).".into());
        }
        let idle = (*descriptor)
            .extension_data
            .map(|ext| ext(strings[4].as_ptr()) as *const IdleInterface)
            .filter(|p| !p.is_null());

        let ui = PluginUi {
            library: Some(library),
            descriptor,
            handle,
            widget,
            kind: info.kind,
            shared,
            window,
            idle,
            _features: features,
            _feature_pointers: pointers,
            _resize: resize,
            _port_map: port_map,
            _external: external,
            _strings: strings,
            _map: map,
            _unmap: unmap,
            sent: HashMap::new(),
        };
        match (&ui.window, ui.kind) {
            (Some(w), _) => {
                // The UI's size: asked for through ui:resize, else its window's.
                let size = ui.shared.size.lock().ok().and_then(|s| *s).or_else(|| w.size_of(ui.widget as u64));
                if let Some((width, height)) = size {
                    w.resize(width, height);
                }
                w.show();
            }
            (None, UiKind::External) if !ui.widget.is_null() => {
                ((*(ui.widget as *mut ExternalWidget)).show)(ui.widget as *mut ExternalWidget);
            }
            _ => {}
        }
        Ok(ui)
    }

    /// Lets the UI do its work (call regularly, e.g. every frame); whether it is still open.
    pub fn idle(&mut self) -> bool {
        unsafe {
            if let Some(w) = &self.window {
                if w.events() {
                    return false;
                }
                if let Some(size) = self.shared.size.lock().ok().and_then(|mut s| s.take()) {
                    w.resize(size.0, size.1);
                }
            }
            match (self.kind, self.idle) {
                (_, Some(idle)) => {
                    if ((*idle).idle)(self.handle) != 0 {
                        return false;
                    }
                }
                (UiKind::External, None) if !self.widget.is_null() => {
                    ((*(self.widget as *mut ExternalWidget)).run)(self.widget as *mut ExternalWidget);
                }
                _ => {}
            }
        }
        !self.shared.closed.lock().map(|c| *c).unwrap_or(false)
    }

    /// Values the UI changed since the last call: (port index, value).
    pub fn take_changes(&self) -> Vec<(u32, f32)> {
        self.shared.changes.lock().map(|mut c| std::mem::take(&mut *c)).unwrap_or_default()
    }

    /// Port index of a symbol.
    pub fn port(&self, symbol: &str) -> Option<u32> {
        self.shared.symbols.get(symbol).copied()
    }

    /// Symbol of a port index.
    pub fn symbol(&self, port: u32) -> Option<&str> {
        self.shared.symbols.iter().find(|(_, p)| **p == port).map(|(s, _)| s.as_str())
    }

    /// Records a value the UI itself set (so it isn't sent back to it).
    pub fn noted(&mut self, port: u32, value: f32) {
        self.sent.insert(port, value);
    }

    /// Tells the UI a port's value (only when it changed since the last time).
    pub fn set(&mut self, port: u32, value: f32) {
        if self.sent.get(&port) == Some(&value) {
            return;
        }
        self.sent.insert(port, value);
        unsafe {
            if let Some(port_event) = (*self.descriptor).port_event {
                port_event(self.handle, port, 4, 0, &value as *const f32 as *const c_void);
            }
        }
    }
}

impl Drop for PluginUi {
    fn drop(&mut self) {
        unsafe {
            if self.kind == UiKind::External && !self.widget.is_null() {
                ((*(self.widget as *mut ExternalWidget)).hide)(self.widget as *mut ExternalWidget);
            }
            ((*self.descriptor).cleanup)(self.handle);
        }
        self.window = None;
        // Unloading UI libraries can crash some toolkits (static destructors); keep it loaded.
        if let Some(library) = self.library.take() {
            std::mem::forget(library);
        }
    }
}
