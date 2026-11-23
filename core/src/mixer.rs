//! Routing the stereo input to the output channels.

use crate::routing::ChannelSource;

/// Fills each output channel from the stereo input according to its route (unity gain).
/// `outputs[c]` must be at least as long as `left`/`right`.
pub fn render(left: &[f32], right: &[f32], routes: &[ChannelSource], outputs: &mut [&mut [f32]]) {
    for (c, out) in outputs.iter_mut().enumerate() {
        let n = out.len().min(left.len()).min(right.len());
        match routes.get(c).copied().unwrap_or(ChannelSource::Off) {
            ChannelSource::Left => out[..n].copy_from_slice(&left[..n]),
            ChannelSource::Right => out[..n].copy_from_slice(&right[..n]),
            ChannelSource::Mono => {
                for i in 0..n {
                    out[i] = (left[i] + right[i]) * 0.5;
                }
            }
            ChannelSource::Off => out[..n].fill(0.0),
        }
        out[n..].fill(0.0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn routes() {
        use ChannelSource::*;
        let (l, r) = ([1.0f32, 1.0], [0.0f32, 0.5]);
        let (mut a, mut b, mut c, mut d) = ([9.0f32; 2], [9.0f32; 2], [9.0f32; 2], [9.0f32; 2]);
        render(&l, &r, &[Left, Right, Mono], &mut [&mut a, &mut b, &mut c, &mut d]);
        assert_eq!(a, [1.0, 1.0]);
        assert_eq!(b, [0.0, 0.5]);
        assert_eq!(c, [0.5, 0.75]);
        assert_eq!(d, [0.0, 0.0]);
    }
}
