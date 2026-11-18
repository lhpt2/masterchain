//! Plugin windows made with GTK 2 or GTK 3 (Calf, Guitarix, eq10q, …), hosted through suil in
//! a GTK window. GTK is loaded at run time (the matching version for the UI), so it isn't a
//! dependency of MasterChain – and since GTK 2 and 3 can't share a process, each such window
//! runs in a small helper process (`masterchain lv2-ui <slot>`).
//!
//! Like [`crate::PluginUi`], the window only exchanges port values: changes are collected
//! ([`ToolkitUi::take_changes`]), values from elsewhere are passed in ([`ToolkitUi::set`]).

use crate::{ffi, string, UiInfo, UiKind, World};
use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CString};
use std::sync::Mutex;

const UI_IDLE: &str = "http://lv2plug.in/ns/extensions/ui#idleInterface";
const UI_MAKE_RESIDENT: &str = "http://lv2plug.in/ns/extensions/ui#makeResident";
const URID_MAP: &str = "http://lv2plug.in/ns/ext/urid#map";
const URID_UNMAP: &str = "http://lv2plug.in/ns/ext/urid#unmap";

#[allow(non_camel_case_types)]
type SuilHost = c_void;
#[allow(non_camel_case_types)]
type SuilInstance = c_void;

#[link(name = "suil-0")]
extern "C" {
    fn suil_host_new(
        write: unsafe extern "C" fn(*mut c_void, u32, u32, u32, *const c_void),
        index: unsafe extern "C" fn(*mut c_void, *const c_char) -> u32,
        subscribe: *const c_void,
        unsubscribe: *const c_void,
    ) -> *mut SuilHost;
    fn suil_host_free(host: *mut SuilHost);
    #[allow(clippy::too_many_arguments)]
    fn suil_instance_new(
        host: *mut SuilHost,
        controller: *mut c_void,
        container_type: *const c_char,
        plugin_uri: *const c_char,
        ui_uri: *const c_char,
        ui_type: *const c_char,
        bundle: *const c_char,
        binary: *const c_char,
        features: *const *const ffi::LV2_Feature,
    ) -> *mut SuilInstance;
    fn suil_instance_free(instance: *mut SuilInstance);
    fn suil_instance_get_widget(instance: *mut SuilInstance) -> *mut c_void;
    fn suil_instance_get_handle(instance: *mut SuilInstance) -> *mut c_void;
    fn suil_instance_port_event(instance: *mut SuilInstance, port: u32, size: u32, format: u32, buffer: *const c_void);
    fn suil_instance_extension_data(instance: *mut SuilInstance, uri: *const c_char) -> *const c_void;
}

/// The few GTK functions needed (the same names in GTK 2 and 3).
struct Gtk {
    _library: libloading::Library,
    window_new: unsafe extern "C" fn(c_int) -> *mut c_void,
    set_title: unsafe extern "C" fn(*mut c_void, *const c_char),
    container_add: unsafe extern "C" fn(*mut c_void, *mut c_void),
    show_all: unsafe extern "C" fn(*mut c_void),
    destroy: unsafe extern "C" fn(*mut c_void),
    events_pending: unsafe extern "C" fn() -> c_int,
    iteration: unsafe extern "C" fn(c_int) -> c_int,
    connect: unsafe extern "C" fn(*mut c_void, *const c_char, *const c_void, *mut c_void, *const c_void, c_int) -> u64,
}

impl Gtk {
    fn load(kind: UiKind) -> Result<Self, String> {
        let name = match kind {
            UiKind::Gtk2 => "libgtk-x11-2.0.so.0",
            UiKind::Gtk3 => "libgtk-3.so.0",
            _ => return Err("not a GTK window".into()),
        };
        unsafe {
            let library = libloading::Library::new(name).map_err(|e| format!("{name} isn't installed: {e}"))?;
            macro_rules! sym {
                ($name:literal) => {
                    *library.get($name).map_err(|e| e.to_string())?
                };
            }
            let init: unsafe extern "C" fn(*mut c_int, *mut *mut *mut c_char) = sym!(b"gtk_init\0");
            init(std::ptr::null_mut(), std::ptr::null_mut());
            Ok(Gtk {
                window_new: sym!(b"gtk_window_new\0"),
                set_title: sym!(b"gtk_window_set_title\0"),
                container_add: sym!(b"gtk_container_add\0"),
                show_all: sym!(b"gtk_widget_show_all\0"),
                destroy: sym!(b"gtk_widget_destroy\0"),
                events_pending: sym!(b"gtk_events_pending\0"),
                iteration: sym!(b"gtk_main_iteration_do\0"),
                connect: sym!(b"g_signal_connect_data\0"),
                _library: library,
            })
        }
    }
}

#[derive(Default)]
struct Shared {
    changes: Mutex<Vec<(u32, f32)>>,
    closed: Mutex<bool>,
    symbols: HashMap<String, u32>,
}

unsafe extern "C" fn write_port(controller: *mut c_void, port: u32, size: u32, protocol: u32, buffer: *const c_void) {
    if controller.is_null() || protocol != 0 || size != 4 || buffer.is_null() {
        return;
    }
    if let Ok(mut changes) = (*(controller as *const Shared)).changes.lock() {
        changes.push((port, *(buffer as *const f32)));
    }
}

unsafe extern "C" fn port_index(controller: *mut c_void, symbol: *const c_char) -> u32 {
    (*(controller as *const Shared)).symbols.get(&string(symbol)).copied().unwrap_or(u32::MAX)
}

unsafe extern "C" fn window_destroyed(_widget: *mut c_void, data: *mut c_void) {
    if let Ok(mut closed) = (*(data as *const Shared)).closed.lock() {
        *closed = true;
    }
}

/// A plugin window made with GTK, in its own GTK window. Only in a helper process.
pub struct ToolkitUi {
    gtk: Gtk,
    host: *mut SuilHost,
    instance: *mut SuilInstance,
    window: *mut c_void,
    shared: Box<Shared>,
    idle: Option<*const crate::ui::IdleInterface>,
    sent: HashMap<u32, f32>,
    _strings: Vec<CString>,
    _features: Vec<ffi::LV2_Feature>,
    _pointers: Vec<*const ffi::LV2_Feature>,
    _map: Box<ffi::LV2_URID_Map>,
    _unmap: Box<ffi::LV2_URID_Unmap>,
}

impl World {
    /// Opens a GTK plugin window (see [`UiKind::Gtk2`], [`UiKind::Gtk3`]); `title` names it.
    pub fn open_toolkit_ui(&self, plugin_uri: &str, title: &str) -> Result<ToolkitUi, String> {
        let info = self.ui_info(plugin_uri).ok_or("This plugin has no window MasterChain can show.")?;
        unsafe { ToolkitUi::open(self, plugin_uri, &info, title) }
    }
}

impl ToolkitUi {
    unsafe fn open(world: &World, plugin_uri: &str, info: &UiInfo, title: &str) -> Result<Self, String> {
        let ui_type = match info.kind {
            UiKind::Gtk2 => "http://lv2plug.in/ns/extensions/ui#GtkUI",
            UiKind::Gtk3 => "http://lv2plug.in/ns/extensions/ui#Gtk3UI",
            _ => return Err("Not a GTK plugin window.".into()),
        };
        let gtk = Gtk::load(info.kind)?;
        let shared = Box::new(Shared { symbols: world.port_symbols(plugin_uri), ..Default::default() });
        let controller = &*shared as *const Shared as *mut c_void;
        let host = suil_host_new(write_port, port_index, std::ptr::null(), std::ptr::null());

        let strings: Vec<CString> = [URID_MAP, URID_UNMAP, UI_MAKE_RESIDENT, UI_IDLE, ui_type, plugin_uri, &info.uri, &info.bundle, &info.binary, title]
            .iter()
            .map(|s| CString::new(*s).unwrap_or_default())
            .collect();
        let urids = &*world.0.urids as *const crate::Urids as *mut c_void;
        let map = Box::new(ffi::LV2_URID_Map { handle: urids, map: crate::urid_map });
        let unmap = Box::new(ffi::LV2_URID_Unmap { handle: urids, unmap: crate::urid_unmap });
        let features = vec![
            ffi::LV2_Feature { uri: strings[0].as_ptr(), data: &*map as *const _ as *mut c_void },
            ffi::LV2_Feature { uri: strings[1].as_ptr(), data: &*unmap as *const _ as *mut c_void },
            ffi::LV2_Feature { uri: strings[2].as_ptr(), data: std::ptr::null_mut() },
            ffi::LV2_Feature { uri: strings[3].as_ptr(), data: std::ptr::null_mut() },
        ];
        let mut pointers: Vec<*const ffi::LV2_Feature> = features.iter().map(|f| f as *const _).collect();
        pointers.push(std::ptr::null());
        let bundle = CString::new(format!("{}/", info.bundle.trim_end_matches('/'))).unwrap_or_default();

        // The UI's own toolkit as the container: suil hands its widget over as it is.
        let instance = suil_instance_new(
            host,
            controller,
            strings[4].as_ptr(),
            strings[5].as_ptr(),
            strings[6].as_ptr(),
            strings[4].as_ptr(),
            bundle.as_ptr(),
            strings[8].as_ptr(),
            pointers.as_ptr(),
        );
        if instance.is_null() {
            suil_host_free(host);
            return Err("The plugin window couldn't be opened.".into());
        }
        let widget = suil_instance_get_widget(instance);
        let window = (gtk.window_new)(0);
        (gtk.set_title)(window, strings[9].as_ptr());
        (gtk.container_add)(window, widget);
        (gtk.connect)(window, c"destroy".as_ptr(), window_destroyed as *const c_void, controller, std::ptr::null(), 0);
        (gtk.show_all)(window);
        let idle = Some(suil_instance_extension_data(instance, strings[3].as_ptr()) as *const crate::ui::IdleInterface).filter(|p| !p.is_null());
        Ok(ToolkitUi {
            gtk,
            host,
            instance,
            window,
            shared,
            idle,
            sent: HashMap::new(),
            _strings: strings,
            _features: features,
            _pointers: pointers,
            _map: map,
            _unmap: unmap,
        })
    }

    /// Runs GTK's pending events and the UI's idle work; whether the window is still open.
    pub fn idle(&mut self) -> bool {
        unsafe {
            let mut n = 0;
            while (self.gtk.events_pending)() != 0 && n < 200 {
                (self.gtk.iteration)(0);
                n += 1;
            }
            if let Some(idle) = self.idle {
                if ((*idle).idle)(suil_instance_get_handle(self.instance)) != 0 {
                    return false;
                }
            }
        }
        !self.shared.closed.lock().map(|c| *c).unwrap_or(false)
    }

    pub fn take_changes(&self) -> Vec<(u32, f32)> {
        self.shared.changes.lock().map(|mut c| std::mem::take(&mut *c)).unwrap_or_default()
    }

    pub fn port(&self, symbol: &str) -> Option<u32> {
        self.shared.symbols.get(symbol).copied()
    }

    pub fn symbol(&self, port: u32) -> Option<&str> {
        self.shared.symbols.iter().find(|(_, p)| **p == port).map(|(s, _)| s.as_str())
    }

    pub fn noted(&mut self, port: u32, value: f32) {
        self.sent.insert(port, value);
    }

    /// Tells the UI a port's value (only when it changed since the last time).
    pub fn set(&mut self, port: u32, value: f32) {
        if self.sent.get(&port) == Some(&value) {
            return;
        }
        self.sent.insert(port, value);
        unsafe { suil_instance_port_event(self.instance, port, 4, 0, &value as *const f32 as *const c_void) };
    }
}

impl Drop for ToolkitUi {
    fn drop(&mut self) {
        unsafe {
            if !self.shared.closed.lock().map(|c| *c).unwrap_or(true) {
                (self.gtk.destroy)(self.window);
            }
            suil_instance_free(self.instance);
            suil_host_free(self.host);
        }
    }
}
