//! JSFX effects (REAPER's text-based plugin format) through ysfx, without graphics.
//!
//! A [`Jsfx`] is loaded on the main thread and then shared with the audio thread. Slider
//! changes from the user go through atomics and reach the effect at the start of the next
//! block; values the effect changes itself are read back after each block.

use std::ffi::{c_char, CStr, CString};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

pub const MAX_SLIDERS: usize = 256;
const GROUPS: usize = MAX_SLIDERS / 64;

#[allow(non_camel_case_types)]
mod ffi {
    use std::ffi::c_char;

    pub enum ysfx_t {}
    pub enum ysfx_config_t {}

    #[repr(C)]
    #[derive(Default)]
    pub struct ysfx_slider_range_t {
        pub def: f64,
        pub min: f64,
        pub max: f64,
        pub inc: f64,
    }

    #[repr(C)]
    pub struct ysfx_gfx_config_t {
        pub user_data: *mut std::ffi::c_void,
        pub pixel_width: u32,
        pub pixel_height: u32,
        pub pixel_stride: u32,
        pub pixels: *mut u8,
        pub scale_factor: f64,
        pub show_menu: extern "C" fn(*mut std::ffi::c_void, *const c_char, i32, i32) -> i32,
        pub set_cursor: extern "C" fn(*mut std::ffi::c_void, i32),
        pub get_drop_file: extern "C" fn(*mut std::ffi::c_void, i32) -> *const c_char,
    }

    pub type Reporter = extern "C" fn(userdata: isize, level: u32, message: *const c_char);

    extern "C" {
        pub fn ysfx_config_new() -> *mut ysfx_config_t;
        pub fn ysfx_config_free(config: *mut ysfx_config_t);
        pub fn ysfx_guess_file_roots(config: *mut ysfx_config_t, path: *const c_char);
        pub fn ysfx_set_import_root(config: *mut ysfx_config_t, root: *const c_char);
        pub fn ysfx_register_builtin_audio_formats(config: *mut ysfx_config_t);
        pub fn ysfx_set_log_reporter(config: *mut ysfx_config_t, reporter: Reporter);
        pub fn ysfx_set_user_data(config: *mut ysfx_config_t, userdata: isize);
        pub fn ysfx_new(config: *mut ysfx_config_t) -> *mut ysfx_t;
        pub fn mc_ysfx_install_functions();
        pub fn ysfx_free(fx: *mut ysfx_t);
        pub fn ysfx_load_file(fx: *mut ysfx_t, path: *const c_char, options: u32) -> bool;
        pub fn ysfx_compile(fx: *mut ysfx_t, options: u32) -> bool;
        pub fn ysfx_get_name(fx: *mut ysfx_t) -> *const c_char;
        pub fn ysfx_get_pdc_delay(fx: *mut ysfx_t) -> f64;
        pub fn ysfx_get_author(fx: *mut ysfx_t) -> *const c_char;
        pub fn ysfx_slider_exists(fx: *mut ysfx_t, index: u32) -> bool;
        pub fn ysfx_slider_get_name(fx: *mut ysfx_t, index: u32) -> *const c_char;
        pub fn ysfx_slider_get_range(fx: *mut ysfx_t, index: u32, range: *mut ysfx_slider_range_t) -> bool;
        pub fn ysfx_slider_is_enum(fx: *mut ysfx_t, index: u32) -> bool;
        pub fn ysfx_slider_get_enum_names(fx: *mut ysfx_t, index: u32, dest: *mut *const c_char, size: u32) -> u32;
        pub fn ysfx_slider_get_enum_name(fx: *mut ysfx_t, index: u32, value: u32) -> *const c_char;
        pub fn ysfx_slider_is_path(fx: *mut ysfx_t, index: u32) -> bool;
        pub fn ysfx_slider_is_initially_visible(fx: *mut ysfx_t, index: u32) -> bool;
        pub fn ysfx_slider_get_value(fx: *mut ysfx_t, index: u32) -> f64;
        pub fn ysfx_slider_set_value(fx: *mut ysfx_t, index: u32, value: f64, notify: bool);
        pub fn ysfx_set_block_size(fx: *mut ysfx_t, size: u32);
        pub fn ysfx_set_sample_rate(fx: *mut ysfx_t, rate: f64);
        pub fn ysfx_init(fx: *mut ysfx_t);
        pub fn ysfx_fetch_slider_changes(fx: *mut ysfx_t, group: u8) -> u64;
        pub fn ysfx_fetch_slider_automations(fx: *mut ysfx_t, group: u8) -> u64;
        pub fn ysfx_has_section(fx: *mut ysfx_t, section: u32) -> bool;
        pub fn ysfx_get_gfx_dim(fx: *mut ysfx_t, dim: *mut u32) -> bool;
        pub fn ysfx_gfx_setup(fx: *mut ysfx_t, config: *mut ysfx_gfx_config_t);
        pub fn ysfx_gfx_add_key(fx: *mut ysfx_t, mods: u32, key: u32, press: bool);
        pub fn ysfx_gfx_update_mouse(fx: *mut ysfx_t, mods: u32, x: i32, y: i32, buttons: u32, wheel: f64, hwheel: f64);
        pub fn ysfx_gfx_set_window_state(fx: *mut ysfx_t, focused: bool, visible: bool, mouse_over: bool);
        pub fn ysfx_gfx_run(fx: *mut ysfx_t) -> bool;
        pub fn ysfx_get_requested_framerate(fx: *mut ysfx_t) -> u32;
        pub fn ysfx_process_float(fx: *mut ysfx_t, ins: *const *const f32, outs: *const *mut f32, num_ins: u32, num_outs: u32, frames: u32);
    }
}

/// A slider as the effect declares it.
#[derive(Clone, Debug, PartialEq)]
pub struct Slider {
    pub index: u32,
    pub name: String,
    pub default: f64,
    pub min: f64,
    pub max: f64,
    pub step: f64,
    /// Names of the values, for a choice slider.
    pub choices: Vec<String>,
    pub visible: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Info {
    pub name: String,
    pub author: String,
    pub sliders: Vec<Slider>,
    /// The size the effect's graphics ask for (points), if it has graphics.
    pub gfx: Option<(u32, u32)>,
}

pub const MOD_SHIFT: u32 = 1;
pub const MOD_CTRL: u32 = 2;
pub const MOD_ALT: u32 = 4;
pub const MOD_SUPER: u32 = 8;
pub const BUTTON_LEFT: u32 = 1;
pub const BUTTON_MIDDLE: u32 = 2;
pub const BUTTON_RIGHT: u32 = 4;
/// Key codes beyond characters (ysfx's key map).
pub mod keys {
    pub const BACKSPACE: u32 = 0x08;
    pub const ESCAPE: u32 = 0x1b;
    pub const DELETE: u32 = 0x7f;
    pub const F1: u32 = 0xe000;
    pub const LEFT: u32 = 0xe00c;
    pub const UP: u32 = 0xe00d;
    pub const RIGHT: u32 = 0xe00e;
    pub const DOWN: u32 = 0xe00f;
    pub const PAGE_UP: u32 = 0xe010;
    pub const PAGE_DOWN: u32 = 0xe011;
    pub const HOME: u32 = 0xe012;
    pub const END: u32 = 0xe013;
    pub const INSERT: u32 = 0xe014;
}

/// What the window reports for a graphics frame.
#[derive(Clone, Debug, Default)]
pub struct GfxInput {
    /// Size in pixels and the display's scale (pixels per point).
    pub width: u32,
    pub height: u32,
    pub scale: f64,
    pub mouse_x: i32,
    pub mouse_y: i32,
    pub buttons: u32,
    pub mods: u32,
    pub wheel: f64,
    pub hwheel: f64,
    /// (mods, key, pressed)
    pub keys: Vec<(u32, u32, bool)>,
    pub focused: bool,
    pub mouse_over: bool,
}

/// The pixels an effect draws into (BGRA). Belongs to the graphics thread.
#[derive(Default)]
pub struct GfxCanvas {
    pub pixels: Vec<u8>,
    pub width: u32,
    pub height: u32,
    scale: f64,
    /// Where ysfx's menu callback finds the handler of the frame being drawn (stable address).
    menu: Box<MenuSlot>,
}

/// A menu handler: (menu spec, x, y) → chosen item (1-based) or 0.
type MenuHandler = dyn FnMut(&str, i32, i32) -> i32;

/// The menu handler of the frame being drawn.
#[derive(Default)]
struct MenuSlot {
    handler: Option<*mut MenuHandler>,
}

extern "C" fn show_menu(user_data: *mut std::ffi::c_void, spec: *const c_char, x: i32, y: i32) -> i32 {
    if user_data.is_null() || spec.is_null() {
        return 0;
    }
    let slot = unsafe { &mut *(user_data as *mut MenuSlot) };
    match slot.handler {
        Some(handler) => unsafe { (*handler)(&string(spec), x, y) },
        None => 0,
    }
}
extern "C" fn no_cursor(_: *mut std::ffi::c_void, _: i32) {}
extern "C" fn no_drop(_: *mut std::ffi::c_void, _: i32) -> *const c_char {
    std::ptr::null()
}

/// A loaded JSFX effect, stereo in and out.
pub struct Jsfx {
    fx: *mut ffi::ysfx_t,
    log: *mut Mutex<String>,
    pub info: Info,
    pub sample_rate: f64,
    block_size: usize,
    /// Values set from outside, waiting for the next block (bits in `pending`).
    queued: Vec<AtomicU64>,
    pending: [AtomicU64; GROUPS],
    /// Current values as last seen.
    values: Vec<AtomicU64>,
    scratch: std::cell::UnsafeCell<[Vec<f32>; 2]>,
}

// The ysfx instance is used by one thread at a time: set up on the main thread, processed on
// the audio thread; everything shared goes through atomics.
unsafe impl Send for Jsfx {}
unsafe impl Sync for Jsfx {}

extern "C" fn report(userdata: isize, level: u32, message: *const c_char) {
    if level >= 2 && userdata != 0 && !message.is_null() {
        let log = unsafe { &*(userdata as *const Mutex<String>) };
        let text = unsafe { CStr::from_ptr(message) }.to_string_lossy();
        if let Ok(mut log) = log.lock() {
            if !log.is_empty() {
                log.push('\n');
            }
            log.push_str(&text);
        }
    }
}

fn string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned()
    }
}

impl Jsfx {
    /// Loads and compiles the effect at `path` and sets the given slider values.
    pub fn load(path: &str, sample_rate: f64, block_size: usize, sliders: &[(u32, f64)]) -> Result<Self, String> {
        Self::load_with_root(path, None, sample_rate, block_size, sliders)
    }

    /// Like [`Jsfx::load`]; imports are also looked for in `import_root` (the JSFX folder the
    /// effect is in, like REAPER's Effects folder).
    pub fn load_with_root(path: &str, import_root: Option<&str>, sample_rate: f64, block_size: usize, sliders: &[(u32, f64)]) -> Result<Self, String> {
        let c_path = CString::new(path).map_err(|_| "invalid path".to_string())?;
        let log = Box::into_raw(Box::new(Mutex::new(String::new())));
        unsafe {
            let config = ffi::ysfx_config_new();
            if config.is_null() {
                drop(Box::from_raw(log));
                return Err("ysfx_config_new failed".into());
            }
            ffi::ysfx_set_log_reporter(config, report);
            ffi::ysfx_set_user_data(config, log as isize);
            ffi::ysfx_guess_file_roots(config, c_path.as_ptr());
            if let Some(root) = import_root.and_then(|r| CString::new(format!("{}/", r.trim_end_matches('/'))).ok()) {
                ffi::ysfx_set_import_root(config, root.as_ptr());
            }
            ffi::ysfx_register_builtin_audio_formats(config);
            let fx = ffi::ysfx_new(config);
            // REAPER's `file_avail` (see cpp/mc_ysfx_ext.cpp), once ysfx has its functions.
            ffi::mc_ysfx_install_functions();
            ffi::ysfx_config_free(config); // the effect keeps its own reference
            if fx.is_null() {
                drop(Box::from_raw(log));
                return Err("ysfx_new failed".into());
            }
            if !(ffi::ysfx_load_file(fx, c_path.as_ptr(), 0) && ffi::ysfx_compile(fx, 0)) {
                let message = (*log).lock().map(|l| l.clone()).unwrap_or_default();
                ffi::ysfx_free(fx);
                drop(Box::from_raw(log));
                return Err(if message.is_empty() { format!("{path} couldn't be loaded") } else { message });
            }
            ffi::ysfx_set_sample_rate(fx, sample_rate);
            ffi::ysfx_set_block_size(fx, block_size as u32);
            ffi::ysfx_init(fx);
            for &(index, value) in sliders {
                if (index as usize) < MAX_SLIDERS && ffi::ysfx_slider_exists(fx, index) {
                    ffi::ysfx_slider_set_value(fx, index, value, true);
                }
            }
            let gfx = ffi::ysfx_has_section(fx, 5).then(|| {
                let mut dim = [0u32; 2];
                ffi::ysfx_get_gfx_dim(fx, dim.as_mut_ptr());
                (if dim[0] == 0 { 400 } else { dim[0] }, if dim[1] == 0 { 300 } else { dim[1] })
            });
            let info = Info { name: string(ffi::ysfx_get_name(fx)), author: string(ffi::ysfx_get_author(fx)), sliders: Self::sliders(fx), gfx };
            let values = (0..MAX_SLIDERS as u32).map(|i| AtomicU64::new(ffi::ysfx_slider_get_value(fx, i).to_bits())).collect();
            Ok(Self {
                fx,
                log,
                info,
                sample_rate,
                block_size,
                queued: (0..MAX_SLIDERS).map(|_| AtomicU64::new(0)).collect(),
                pending: Default::default(),
                values,
                scratch: std::cell::UnsafeCell::new([vec![0.0; block_size], vec![0.0; block_size]]),
            })
        }
    }

    unsafe fn sliders(fx: *mut ffi::ysfx_t) -> Vec<Slider> {
        (0..MAX_SLIDERS as u32)
            .filter(|&i| ffi::ysfx_slider_exists(fx, i))
            .map(|index| {
                let mut range = ffi::ysfx_slider_range_t::default();
                ffi::ysfx_slider_get_range(fx, index, &mut range);
                let choices = if ffi::ysfx_slider_is_enum(fx, index) {
                    let count = ffi::ysfx_slider_get_enum_names(fx, index, std::ptr::null_mut(), 0);
                    (0..count).map(|v| string(ffi::ysfx_slider_get_enum_name(fx, index, v))).collect()
                } else {
                    Vec::new()
                };
                let name = string(ffi::ysfx_slider_get_name(fx, index));
                Slider {
                    index,
                    name: if name.is_empty() { format!("Slider {}", index + 1) } else { name },
                    default: range.def,
                    min: range.min,
                    max: range.max,
                    step: range.inc,
                    choices,
                    visible: ffi::ysfx_slider_is_initially_visible(fx, index) && !ffi::ysfx_slider_is_path(fx, index),
                }
            })
            .collect()
    }

    /// Any thread: sets a slider; takes effect at the next block.
    pub fn set_slider(&self, index: u32, value: f64) {
        let i = index as usize;
        if i >= MAX_SLIDERS {
            return;
        }
        self.queued[i].store(value.to_bits(), Ordering::Relaxed);
        self.values[i].store(value.to_bits(), Ordering::Relaxed);
        self.pending[i / 64].fetch_or(1 << (i % 64), Ordering::Release);
    }

    /// Any thread: whether a value set with [`Jsfx::set_slider`] still waits for the next block
    /// (the effect itself doesn't have it yet).
    pub fn is_pending(&self, index: u32) -> bool {
        let i = index as usize;
        i < MAX_SLIDERS && self.pending[i / 64].load(Ordering::Acquire) & (1 << (i % 64)) != 0
    }

    /// Any thread: the slider's current value.
    pub fn slider(&self, index: u32) -> f64 {
        self.values.get(index as usize).map_or(0.0, |v| f64::from_bits(v.load(Ordering::Relaxed)))
    }

    /// All declared sliders with their current values.
    pub fn slider_values(&self) -> Vec<(u32, f64)> {
        self.info.sliders.iter().map(|s| (s.index, self.slider(s.index))).collect()
    }

    /// Graphics thread only (always the same one): passes the input on, runs @gfx and
    /// returns whether the canvas changed. The canvas is (re)set up when the size changes.
    pub fn gfx_frame(&self, canvas: &mut GfxCanvas, input: &GfxInput) -> bool {
        self.gfx_frame_with_menu(canvas, input, &mut |_, _, _| 0)
    }

    /// Like [`Jsfx::gfx_frame`]; a menu the effect shows (`gfx_showmenu`) goes to `menu`,
    /// which returns the chosen item (1-based) or 0.
    pub fn gfx_frame_with_menu(&self, canvas: &mut GfxCanvas, input: &GfxInput, menu: &mut dyn FnMut(&str, i32, i32) -> i32) -> bool {
        if self.info.gfx.is_none() || input.width == 0 || input.height == 0 {
            return false;
        }
        unsafe {
            let resized = canvas.width != input.width || canvas.height != input.height || canvas.scale != input.scale;
            if resized {
                canvas.width = input.width;
                canvas.height = input.height;
                canvas.scale = input.scale.max(1.0);
                canvas.pixels = vec![0; (input.width * input.height * 4) as usize];
                let mut config = ffi::ysfx_gfx_config_t {
                    user_data: &mut *canvas.menu as *mut MenuSlot as *mut std::ffi::c_void,
                    pixel_width: canvas.width,
                    pixel_height: canvas.height,
                    pixel_stride: canvas.width * 4,
                    pixels: canvas.pixels.as_mut_ptr(),
                    scale_factor: canvas.scale,
                    show_menu,
                    set_cursor: no_cursor,
                    get_drop_file: no_drop,
                };
                ffi::ysfx_gfx_setup(self.fx, &mut config);
            }
            ffi::ysfx_gfx_set_window_state(self.fx, input.focused, true, input.mouse_over);
            ffi::ysfx_gfx_update_mouse(self.fx, input.mods, input.mouse_x, input.mouse_y, input.buttons, input.wheel, input.hwheel);
            for &(mods, key, press) in &input.keys {
                ffi::ysfx_gfx_add_key(self.fx, mods, key, press);
            }
            // The handler is only reachable while this frame is drawn.
            let handler: *mut (dyn FnMut(&str, i32, i32) -> i32 + '_) = menu;
            #[allow(clippy::missing_transmute_annotations)]
            let handler: *mut MenuHandler = std::mem::transmute(handler);
            canvas.menu.handler = Some(handler);
            let changed = ffi::ysfx_gfx_run(self.fx) || resized;
            canvas.menu.handler = None;
            changed
        }
    }

    /// Frames per second the graphics ask for.
    /// The ysfx instance itself (`ysfx_t *`), for code that calls ysfx's C API directly – the
    /// macOS app draws plugin windows with it. Valid as long as this effect lives.
    pub fn raw(&self) -> *mut std::ffi::c_void {
        self.fx as *mut std::ffi::c_void
    }

    /// The latency the effect declares (`pdc_delay`), in frames.
    pub fn latency(&self) -> u32 {
        let frames = unsafe { ffi::ysfx_get_pdc_delay(self.fx) };
        if frames.is_finite() && frames > 0.0 {
            frames.round() as u32
        } else {
            0
        }
    }

    pub fn gfx_framerate(&self) -> u32 {
        unsafe { ffi::ysfx_get_requested_framerate(self.fx) }.clamp(1, 60)
    }

    /// Audio thread only (one at a time): processes a stereo block in place (in pieces of the
    /// block size it was loaded with).
    pub fn process(&self, left: &mut [f32], right: &mut [f32]) {
        let frames = left.len().min(right.len());
        for start in (0..frames).step_by(self.block_size.max(1)) {
            let end = (start + self.block_size).min(frames);
            self.process_block(&mut left[start..end], &mut right[start..end]);
        }
    }

    fn process_block(&self, left: &mut [f32], right: &mut [f32]) {
        let frames = left.len();
        unsafe {
            for group in 0..GROUPS {
                let mut bits = self.pending[group].swap(0, Ordering::Acquire);
                while bits != 0 {
                    let bit = bits.trailing_zeros() as usize;
                    bits &= bits - 1;
                    let index = group * 64 + bit;
                    let value = f64::from_bits(self.queued[index].load(Ordering::Relaxed));
                    ffi::ysfx_slider_set_value(self.fx, index as u32, value, true);
                }
            }
            let scratch = &mut *self.scratch.get();
            scratch[0][..frames].copy_from_slice(&left[..frames]);
            scratch[1][..frames].copy_from_slice(&right[..frames]);
            let ins = [scratch[0].as_ptr(), scratch[1].as_ptr()];
            let outs = [left.as_mut_ptr(), right.as_mut_ptr()];
            ffi::ysfx_process_float(self.fx, ins.as_ptr(), outs.as_ptr(), 2, 2, frames as u32);
            // Values the effect changed itself.
            for group in 0..GROUPS as u8 {
                let mut bits = ffi::ysfx_fetch_slider_changes(self.fx, group) | ffi::ysfx_fetch_slider_automations(self.fx, group);
                while bits != 0 {
                    let bit = bits.trailing_zeros() as usize;
                    bits &= bits - 1;
                    let index = group as usize * 64 + bit;
                    self.values[index].store(ffi::ysfx_slider_get_value(self.fx, index as u32).to_bits(), Ordering::Relaxed);
                }
            }
        }
    }
}

impl Drop for Jsfx {
    fn drop(&mut self) {
        unsafe {
            ffi::ysfx_free(self.fx);
            drop(Box::from_raw(self.log));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loads_and_processes_a_gain_effect() {
        let dir = std::env::temp_dir().join(format!("ysfx-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("gain.jsfx");
        std::fs::write(
            &path,
            "desc:Test gain\nslider1:gain_db=0<-24,24,0.1>Gain (dB)\nslider2:mode=0<0,2,1{Normal,Inverted,Mute}>Mode\n\
             @slider\ng = 10^(gain_db/20) * (mode == 1 ? -1 : mode == 2 ? 0 : 1);\n@sample\nspl0 *= g;\nspl1 *= g;\n",
        )
        .unwrap();
        let fx = Jsfx::load(path.to_str().unwrap(), 48_000.0, 512, &[(0, -6.0206)]).unwrap();
        assert_eq!(fx.info.name, "Test gain");
        assert_eq!(fx.info.sliders.len(), 2);
        assert_eq!(fx.info.sliders[1].choices, vec!["Normal", "Inverted", "Mute"]);
        let (mut l, mut r) = (vec![1.0f32; 256], vec![0.5f32; 256]);
        fx.process(&mut l, &mut r);
        assert!((l[100] - 0.5).abs() < 1e-3 && (r[100] - 0.25).abs() < 1e-3, "{} {}", l[100], r[100]);
        fx.set_slider(1, 1.0);
        let (mut l, mut r) = (vec![1.0f32; 256], vec![1.0f32; 256]);
        fx.process(&mut l, &mut r);
        assert!((l[100] + 0.5).abs() < 1e-3, "{}", l[100]);
        assert_eq!(fx.slider(1), 1.0);
        assert!(Jsfx::load("/nonexistent", 48_000.0, 512, &[]).is_err());
        assert_eq!(fx.info.gfx, None);

        let gfx_path = dir.join("draw.jsfx");
        std::fs::write(&gfx_path, "desc:Draw\n@gfx 200 100\ngfx_r=1;gfx_g=0;gfx_b=0;gfx_a=1;\ngfx_rect(10,10,50,20);\ngfx_x=10;gfx_y=50;gfx_drawstr(\"Hello\");\n").unwrap();
        let fx = Jsfx::load(gfx_path.to_str().unwrap(), 48_000.0, 512, &[]).unwrap();
        assert_eq!(fx.info.gfx, Some((200, 100)));
        let mut canvas = GfxCanvas::default();
        let input = GfxInput { width: 200, height: 100, scale: 1.0, ..Default::default() };
        assert!(fx.gfx_frame(&mut canvas, &input));
        let px = |x: usize, y: usize| &canvas.pixels[(y * 200 + x) * 4..(y * 200 + x) * 4 + 3];
        assert_eq!(px(20, 15), &[0, 0, 255]); // BGR: red rectangle
        let text: usize = (50..60).flat_map(|y| (10..50).map(move |x| (x, y))).filter(|&(x, y)| px(x, y)[2] > 100).count();
        assert!(text > 10, "text drawn: {text} pixels");

        // A menu: the handler gets its spec, the effect gets the choice.
        let menu_path = dir.join("menu.jsfx");
        std::fs::write(&menu_path, "desc:Menu\n@gfx 100 100\nmouse_cap & 2 ? choice = gfx_showmenu(\"First|#Greyed|>Sub|One|<Two\");\ngfx_x=0;gfx_y=0;gfx_r=1;gfx_drawnumber(choice,0);\n").unwrap();
        let fx = Jsfx::load(menu_path.to_str().unwrap(), 48_000.0, 512, &[]).unwrap();
        let mut canvas = GfxCanvas::default();
        let mut seen = String::new();
        let input = GfxInput { width: 100, height: 100, scale: 1.0, buttons: BUTTON_RIGHT, ..Default::default() };
        fx.gfx_frame_with_menu(&mut canvas, &input, &mut |spec, _, _| {
            seen = spec.to_string();
            4
        });
        assert_eq!(seen, "First|#Greyed|>Sub|One|<Two");
        let _ = std::fs::remove_dir_all(dir);
    }

    // A plugin that keeps its settings in `@serialize` (like ReEQ): its state saved from one
    // instance and loaded into another one that runs – what applying a preset does.
    #[test]
    fn serialized_state_reaches_a_running_effect() {
        #[repr(C)]
        struct StateSlider { index: u32, value: f64 }
        #[repr(C)]
        struct State { sliders: *mut StateSlider, slider_count: u32, data: *mut u8, data_size: usize }
        extern "C" {
            fn ysfx_save_state(fx: *mut ffi::ysfx_t) -> *mut State;
            fn ysfx_load_state(fx: *mut ffi::ysfx_t, state: *mut State) -> bool;
            fn ysfx_state_free(state: *mut State);
        }
        let dir = std::env::temp_dir().join(format!("ysfx-state-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let code = |init: &str| format!("desc:Serialized\nslider1:mix=1<0,1,0.01>Mix\n@init\n{init}\n@serialize\nfile_var(0, gain);\n@sample\nspl0 *= gain * mix;\nspl1 *= gain * mix;\n");
        let (a, b) = (dir.join("a.jsfx"), dir.join("b.jsfx"));
        std::fs::write(&a, code("gain = 0.25;")).unwrap();
        std::fs::write(&b, code("gain = 1;")).unwrap();
        let source = Jsfx::load(a.to_str().unwrap(), 48_000.0, 64, &[]).unwrap();
        let target = Jsfx::load(b.to_str().unwrap(), 48_000.0, 64, &[]).unwrap();
        let run = |fx: &Jsfx| {
            let (mut l, mut r) = (vec![1.0f32; 64], vec![1.0f32; 64]);
            fx.process(&mut l, &mut r);
            l[63]
        };
        assert_eq!(run(&target), 1.0);
        target.set_slider(0, 0.5);
        assert!(target.is_pending(0) && !target.is_pending(1));
        target.set_slider(0, 1.0);
        run(&target);
        assert!(!target.is_pending(0));
        unsafe {
            let state = ysfx_save_state(source.fx);
            assert!(!state.is_null());
            let data = std::slice::from_raw_parts((*state).data, (*state).data_size).to_vec();
            assert_eq!(data.len(), 4); // one value, as REAPER stores it
            ysfx_state_free(state);
            // as JSFXNode.loadState passes it
            let mut sliders = [StateSlider { index: 0, value: 1.0 }];
            let mut bytes = data.clone();
            let mut state = State { sliders: sliders.as_mut_ptr(), slider_count: 1, data: bytes.as_mut_ptr(), data_size: bytes.len() };
            assert!(ysfx_load_state(target.fx, &mut state));
        }
        assert_eq!(run(&target), 0.25);
        std::fs::remove_dir_all(&dir).ok();
    }

    // A plugin that reads its state only when all of it is there (`file_avail(0) >= n`, as
    // "Classic Stereo Loudness Meter" does): `file_avail` counts the values left, as in REAPER.
    #[test]
    fn file_avail_counts_the_values_left() {
        #[repr(C)]
        struct State { sliders: *mut u8, slider_count: u32, data: *mut u8, data_size: usize }
        extern "C" {
            fn ysfx_save_state(fx: *mut ffi::ysfx_t) -> *mut State;
            fn ysfx_load_state(fx: *mut ffi::ysfx_t, state: *mut State) -> bool;
            fn ysfx_state_free(state: *mut State);
        }
        let dir = std::env::temp_dir().join(format!("ysfx-avail-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let code = |init: &str| format!("desc:Avail\n@init\n{init}\n@serialize\nfile_avail(0) >= 0 ? (\n  file_avail(0) >= 3 ? (file_var(0, version); file_var(0, a); file_var(0, b););\n) : (\n  version = 7; file_var(0, version); file_var(0, a); file_var(0, b);\n);\n@sample\nspl0 = a + b * 10;\n");
        let (a, b) = (dir.join("a.jsfx"), dir.join("b.jsfx"));
        std::fs::write(&a, code("a = 2; b = 3;")).unwrap();
        std::fs::write(&b, code("a = 0; b = 0;")).unwrap();
        let source = Jsfx::load(a.to_str().unwrap(), 48_000.0, 64, &[]).unwrap();
        let target = Jsfx::load(b.to_str().unwrap(), 48_000.0, 64, &[]).unwrap();
        unsafe {
            let state = ysfx_save_state(source.fx);
            assert_eq!((*state).data_size, 12);
            assert!(ysfx_load_state(target.fx, state));
            ysfx_state_free(state);
        }
        let (mut l, mut r) = (vec![0.0f32; 64], vec![0.0f32; 64]);
        target.process(&mut l, &mut r);
        assert_eq!(l[63], 32.0);
        std::fs::remove_dir_all(&dir).ok();
    }
}
