//! Measures a JSFX's processing cost per block (average and peaks), at 48 kHz in 528-frame blocks:
//!   cargo run --release -p masterchain-ysfx --example bench_meter -- <file.jsfx>
use std::time::Instant;
fn main() {
    let path = std::env::args().nth(1).unwrap();
    let fx = masterchain_ysfx::Jsfx::load(&path, 48_000.0, 528, &[]).unwrap();
    let (mut l, mut r) = (vec![0.0f32; 528], vec![0.0f32; 528]);
    let mut phase = 0.0f32;
    let (mut total, mut max) = (0f64, 0f64);
    let n = 20000;
    for b in 0..n {
        for i in 0..528 { phase += 0.06; l[i] = phase.sin() * 0.3; r[i] = l[i]; }
        let t = Instant::now();
        fx.process(&mut l, &mut r);
        let d = t.elapsed().as_secs_f64();
        if d > 0.0003 { println!("block {b} ({:.2} s): {:.0} us", b as f64 * 0.011, d * 1e6); }
        if b > 500 { total += d; max = max.max(d); }
    }
    let budget = 528.0 / 48000.0;
    println!("avg {:.1} us ({:.2} %)  max {:.1} us ({:.2} %)", total / (n - 501) as f64 * 1e6, total / (n - 501) as f64 / budget * 100.0, max * 1e6, max / budget * 100.0);
}
