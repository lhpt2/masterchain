//! Loads JSFX files, runs their graphics once and writes each frame as a PPM image.
//! Usage: gfxcheck <out-dir> <file.jsfx>…
use masterchain_ysfx::{GfxCanvas, GfxInput, Jsfx};

fn main() {
    let mut args = std::env::args().skip(1);
    let out = std::path::PathBuf::from(args.next().unwrap());
    let root = std::env::var("JSFX_ROOT").ok();
    std::fs::create_dir_all(&out).unwrap();
    for path in args {
        let name = std::path::Path::new(&path).file_stem().unwrap().to_string_lossy().into_owned();
        match Jsfx::load_with_root(&path, root.as_deref(), 48_000.0, 512, &[]) {
            Err(e) => println!("LOAD-ERROR {name}: {}", e.lines().next().unwrap_or("")),
            Ok(fx) => {
                let Some((w, h)) = fx.info.gfx else {
                    println!("NO-GFX {name}");
                    continue;
                };
                let (mut l, mut r) = (vec![0.3f32; 512], vec![0.3f32; 512]);
                for _ in 0..20 {
                    fx.process(&mut l, &mut r);
                }
                let (w, h) = (w.clamp(200, 1200), h.clamp(150, 900));
                let mut canvas = GfxCanvas::default();
                let input = GfxInput { width: w, height: h, scale: 1.0, mouse_x: -1, mouse_y: -1, mouse_over: false, ..Default::default() };
                for _ in 0..3 {
                    fx.gfx_frame(&mut canvas, &input);
                }
                let lit = canvas.pixels.chunks(4).filter(|p| p[0] as u32 + p[1] as u32 + p[2] as u32 > 30).count();
                let mut ppm = format!("P6 {w} {h} 255\n").into_bytes();
                for p in canvas.pixels.chunks(4) {
                    ppm.extend([p[2], p[1], p[0]]);
                }
                std::fs::write(out.join(format!("{name}.ppm")), ppm).unwrap();
                println!("OK {name} {w}x{h} drawn={:.0}%", 100.0 * lit as f64 / (w * h) as f64);
            }
        }
    }
}
