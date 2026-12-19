//! JSFX graphics on their own thread.

use super::*;

// --- JSFX graphics ------------------------------------------------------------------------
//
// ysfx wants all graphics calls on one dedicated thread, in the process that runs the effect.
// Windows ask for a frame with their size and input; the thread runs @gfx and writes the
// pixels (BGRA) to a file in the runtime directory (memory), which the window shows.

struct GfxJob {
    slot: Uuid,
    fx: Arc<Jsfx>,
    input: masterchain_ysfx::GfxInput,
    /// Button states to run a frame with first (presses and releases within one window frame).
    steps: Vec<u32>,
    reply: std::sync::mpsc::Sender<Result<String, String>>,
}

static GFX: std::sync::OnceLock<Mutex<std::sync::mpsc::Sender<GfxJob>>> = std::sync::OnceLock::new();

/// Effects with a menu open (gfx_showmenu), waiting for the window's choice.
static GFX_MENUS: std::sync::OnceLock<Mutex<HashMap<Uuid, std::sync::mpsc::Sender<i32>>>> = std::sync::OnceLock::new();

/// `gfx-menu <slot> <choice>`: the item chosen in an effect's menu (0: none).
pub(crate) fn gfx_menu_choice(args: &str) -> Result<String, String> {
    let mut words = args.split_whitespace();
    let slot: Uuid = words.next().and_then(|w| w.parse().ok()).ok_or("gfx-menu <slot> <choice>")?;
    let choice: i32 = words.next().and_then(|w| w.parse().ok()).unwrap_or(0);
    let waiting = GFX_MENUS.get_or_init(Default::default).lock().unwrap().remove(&slot);
    match waiting {
        Some(tx) => {
            let _ = tx.send(choice);
            Ok(String::new())
        }
        None => Err("No menu is open for this effect.".into()),
    }
}

pub fn gfx_file(slot: Uuid) -> PathBuf {
    crate::control::socket_path().with_file_name(format!("masterchain-gfx-{slot}.bgra"))
}

fn gfx_thread(jobs: std::sync::mpsc::Receiver<GfxJob>) {
    struct Canvas {
        canvas: masterchain_ysfx::GfxCanvas,
        fx: std::sync::Weak<Jsfx>,
        used: Instant,
    }
    let mut canvases: HashMap<Uuid, Canvas> = HashMap::new();
    while let Ok(job) = jobs.recv() {
        let entry = canvases.entry(job.slot).or_insert_with(|| Canvas { canvas: Default::default(), fx: Arc::downgrade(&job.fx), used: Instant::now() });
        if !std::ptr::eq(entry.fx.as_ptr(), Arc::as_ptr(&job.fx)) {
            // The effect was loaded again: a new canvas has to be set up.
            *entry = Canvas { canvas: Default::default(), fx: Arc::downgrade(&job.fx), used: Instant::now() };
        }
        entry.used = Instant::now();
        // A menu the effect opens is sent to the window as the answer to this request; the
        // frame then waits for the choice (gfx-menu), and the next request gets the picture.
        let mut reply = Some(job.reply.clone());
        let slot = job.slot;
        for &buttons in &job.steps {
            let input = masterchain_ysfx::GfxInput { buttons, ..job.input.clone() };
            job.fx.gfx_frame(&mut entry.canvas, &input);
        }
        let changed = !job.steps.is_empty() | job.fx.gfx_frame_with_menu(&mut entry.canvas, &job.input, &mut |spec, x, y| {
            let Some(reply) = reply.take() else { return 0 };
            let (tx, rx) = std::sync::mpsc::channel();
            GFX_MENUS.get_or_init(Default::default).lock().unwrap().insert(slot, tx);
            let _ = reply.send(Ok(format!("menu {x} {y} {spec}")));
            let choice = rx.recv_timeout(Duration::from_secs(120)).unwrap_or(0);
            GFX_MENUS.get_or_init(Default::default).lock().unwrap().remove(&slot);
            choice
        });
        if reply.is_none() {
            continue; // answered with the menu
        }
        let path = gfx_file(job.slot);
        let result = if changed || !path.exists() {
            std::fs::write(&path, &entry.canvas.pixels).map_err(|e| e.to_string())
        } else {
            Ok(())
        };
        let (w, h) = (entry.canvas.width, entry.canvas.height);
        let fps = job.fx.gfx_framerate();
        drop(job.fx);
        let _ = job.reply.send(result.map(|_| format!("{w} {h} {} {fps} {}", changed as u8, path.display())));
        // Canvases of windows that went away.
        canvases.retain(|slot, c| {
            let keep = c.used.elapsed() < Duration::from_secs(30) && c.fx.strong_count() > 0;
            if !keep {
                let _ = std::fs::remove_file(gfx_file(*slot));
            }
            keep
        });
    }
}

/// `gfx <slot> <width> <height> <scale> <x> <y> <buttons> <mods> <wheel> <hwheel> <focused>
/// <over> <steps: b,b,… or -> [<mods>:<key>:<0|1> …]` → `<width> <height> <changed> <fps> <file>`
pub(crate) fn gfx_request(args: &str, find: &dyn Fn(Uuid) -> Option<Arc<Jsfx>>) -> Result<String, String> {
    let words: Vec<&str> = args.split_whitespace().collect();
    if words.len() < 13 {
        return Err("gfx: not enough arguments".into());
    }
    let slot: Uuid = words[0].parse().map_err(|_| "gfx: bad slot")?;
    let num = |i: usize| words[i].parse::<f64>().unwrap_or(0.0);
    let steps = words[12].split(',').filter_map(|b| b.parse().ok()).collect();
    let keys = words[13..]
        .iter()
        .filter_map(|k| {
            let mut parts = k.split(':');
            Some((parts.next()?.parse().ok()?, parts.next()?.parse().ok()?, parts.next()? == "1"))
        })
        .collect();
    let input = masterchain_ysfx::GfxInput {
        width: num(1) as u32,
        height: num(2) as u32,
        scale: num(3),
        mouse_x: num(4) as i32,
        mouse_y: num(5) as i32,
        buttons: num(6) as u32,
        mods: num(7) as u32,
        wheel: num(8),
        hwheel: num(9),
        focused: words[10] == "1",
        mouse_over: words[11] == "1",
        keys,
    };
    let fx = find(slot).ok_or("gfx: no such effect")?;
    let (reply, answer) = std::sync::mpsc::channel();
    GFX.get().ok_or("gfx: not running")?.lock().unwrap().send(GfxJob { slot, fx, input, steps, reply }).map_err(|e| e.to_string())?;
    answer.recv().map_err(|e| e.to_string())?
}

/// The process an effect runs in, if it has its own (by the slot at the start of `args`).
pub(super) fn bridge_of(service: &Mutex<Service>, args: &str) -> Option<Arc<crate::bridge::Bridge>> {
    let slot: Uuid = args.split_whitespace().next()?.parse().ok()?;
    service.lock().unwrap().bridges.get(&slot).cloned()
}

/// Starts the JSFX graphics thread (once).
pub(crate) fn start_gfx_thread() {
    if GFX.get().is_some() {
        return;
    }
    let (gfx_jobs, gfx_receiver) = std::sync::mpsc::channel();
    if GFX.set(Mutex::new(gfx_jobs)).is_ok() {
        let _ = std::thread::Builder::new().name("jsfx-gfx".into()).spawn(move || gfx_thread(gfx_receiver));
    }
}
