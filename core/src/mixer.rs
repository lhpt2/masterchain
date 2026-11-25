//! Routing the stereo input (and the device's inputs) to the output channels.

use crate::routing::ChannelSource;

/// Fills one output channel from its source (unity gain): a side of the stereo mix, their
/// mono sum, or one of the device's `inputs`. Missing sources and samples are silence.
pub fn render_channel(source: ChannelSource, left: &[f32], right: &[f32], inputs: &[&[f32]], out: &mut [f32]) {
    let n = match source {
        ChannelSource::Left => copy(left, out),
        ChannelSource::Right => copy(right, out),
        ChannelSource::Mono => {
            let n = out.len().min(left.len()).min(right.len());
            for i in 0..n {
                out[i] = (left[i] + right[i]) * 0.5;
            }
            n
        }
        ChannelSource::Input(index) => inputs.get(index as usize).map_or(0, |input| copy(input, out)),
        // Input mixes are the engine's (see masterchain-engine).
        ChannelSource::Off | ChannelSource::Mix { .. } => 0,
    };
    out[n..].fill(0.0);
}

fn copy(source: &[f32], out: &mut [f32]) -> usize {
    let n = out.len().min(source.len());
    out[..n].copy_from_slice(&source[..n]);
    n
}

/// Fills each output channel from the stereo input according to its route (unity gain).
pub fn render(left: &[f32], right: &[f32], routes: &[ChannelSource], outputs: &mut [&mut [f32]]) {
    for (c, out) in outputs.iter_mut().enumerate() {
        render_channel(routes.get(c).copied().unwrap_or(ChannelSource::Off), left, right, &[], out);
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

    #[test]
    fn inputs_play_mono_and_missing_ones_are_silent() {
        let mic = [0.25f32, -0.5];
        let mut out = [9.0f32; 2];
        render_channel(ChannelSource::Input(0), &[], &[], &[&mic], &mut out);
        assert_eq!(out, mic);
        render_channel(ChannelSource::Input(3), &[], &[], &[&mic], &mut out);
        assert_eq!(out, [0.0, 0.0]);
        assert_eq!(ChannelSource::from_raw(65), ChannelSource::Input(1));
        assert_eq!(ChannelSource::Input(1).raw(), 65);
        assert_eq!(ChannelSource::from_raw(10), ChannelSource::Off);
    }
}
