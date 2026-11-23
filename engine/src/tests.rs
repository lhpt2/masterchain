use super::*;
use masterchain_core::eq::EqProfile;

struct Signal {
    left: Vec<f32>,
    right: Vec<f32>,
    device: Vec<Vec<f32>>,
    pairs: Vec<(Vec<f32>, Vec<f32>)>,
}

impl Inputs for Signal {
    fn left(&self) -> &[f32] {
        &self.left
    }
    fn right(&self) -> &[f32] {
        &self.right
    }
    fn device(&self, index: usize) -> Option<&[f32]> {
        self.device.get(index).map(|d| d.as_slice())
    }
    fn pair(&self, pair: usize) -> Option<(&[f32], &[f32])> {
        self.pairs
            .get(pair)
            .map(|(l, r)| (l.as_slice(), r.as_slice()))
    }
}

fn signal(frames: usize) -> Signal {
    Signal {
        left: (0..frames).map(|i| (i + 1) as f32).collect(),
        right: (0..frames).map(|i| -((i + 1) as f32)).collect(),
        device: vec![vec![0.5; frames]],
        pairs: vec![],
    }
}

/// Runs the engine and returns each channel's output.
fn run(core: &mut Core, inputs: &Signal, frames: usize, channels: usize) -> Vec<Vec<f32>> {
    let mut out = vec![vec![99.0; frames]; channels];
    core.process(inputs, frames, |c, offset, samples| {
        out[c][offset..offset + samples.len()].copy_from_slice(samples)
    });
    out
}

struct Scale(f32);
impl Plugin for Scale {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        left.iter_mut()
            .chain(right.iter_mut())
            .for_each(|s| *s *= self.0);
    }
}

fn scale_chain(pairs: usize, pair: usize, factor: f32) -> Chains {
    let mut chains: Vec<Vec<Effect>> = (0..pairs).map(|_| Vec::new()).collect();
    chains[pair].push(Effect {
        id: Uuid::new_v4(),
        processor: Processor::Plugin(Box::new(Scale(factor))),
        input_gain: 1.0,
        output_gain: 1.0,
    });
    Chains(chains)
}

#[test]
fn routes_each_channel_including_inputs() {
    use ChannelSource::*;
    let (handle, mut core) = new(5, None);
    handle
        .params()
        .set_routes(&[Right, Left, Mono, Input(0), Input(4)]);
    let out = run(&mut core, &signal(3), 3, 5);
    assert_eq!(out[0], [-1.0, -2.0, -3.0]);
    assert_eq!(out[1], [1.0, 2.0, 3.0]);
    assert_eq!(out[2], [0.0, 0.0, 0.0]);
    assert_eq!(out[3], [0.5, 0.5, 0.5]);
    assert_eq!(out[4], [0.0, 0.0, 0.0]); // no such input
}

#[test]
fn chains_run_after_routing_and_aux_pairs_get_the_result() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(6, None);
    // The chain on 1/2 sees the routed (swapped, mono) signal – the macOS order.
    handle
        .params()
        .set_routes(&[Right, Mono, Left, Right, Off, Off]);
    handle.params().set_follows(&[None, None, Some(0)]);
    handle.params().set_gains(&[1.0, 1.0, 1.0, 1.0, 0.5, 0.5]);
    handle.set_chains(scale_chain(3, 0, 2.0)).ok().unwrap();
    let out = run(&mut core, &signal(2), 2, 6);
    assert_eq!(out[0], [-2.0, -4.0]);
    assert_eq!(out[1], [0.0, 0.0]);
    assert_eq!(out[2], [1.0, 2.0]); // no chain on 3/4
    assert_eq!(out[4], [-1.0, -2.0]); // 5/6 follows 1/2: after its chain, at its own volume
    assert_eq!(out[5], [0.0, 0.0]);
}

#[test]
fn volume_ramps_and_meters_report_peaks() {
    let (handle, mut core) = new(2, None);
    handle
        .params()
        .set_routes(&[ChannelSource::Left, ChannelSource::Left]);
    let ones = Signal {
        left: vec![1.0; 4],
        right: vec![1.0; 4],
        device: vec![],
        pairs: vec![],
    };
    handle.params().set_gains(&[1.0, 1.0]);
    run(&mut core, &ones, 4, 2);
    assert_eq!(handle.params().take_meters(), [1.0, 1.0]);
    handle.params().set_gains(&[0.0, 1.0]);
    let out = run(&mut core, &ones, 4, 2);
    assert_eq!(out[0], [1.0, 0.75, 0.5, 0.25]);
    assert_eq!(out[1], [1.0; 4]);
    assert_eq!(run(&mut core, &ones, 4, 2)[0], [0.0; 4]);
}

#[test]
fn pair_inputs_are_mixed_before_the_chain_and_after_an_aux_copy() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(4, None);
    handle.params().set_routes(&[Left, Right, Left, Right]);
    handle.params().set_follows(&[None, Some(0)]);
    handle.set_chains(scale_chain(2, 0, 10.0)).ok().unwrap();
    let inputs = Signal {
        left: vec![1.0; 2],
        right: vec![2.0; 2],
        device: vec![],
        pairs: vec![(vec![0.1; 2], vec![0.2; 2]), (vec![0.01; 2], vec![0.02; 2])],
    };
    let out = run(&mut core, &inputs, 2, 4);
    assert!((out[0][0] - 11.0).abs() < 1e-5);
    assert!((out[1][0] - 22.0).abs() < 1e-5);
    assert!((out[2][0] - 11.01).abs() < 1e-5);
    assert!((out[3][0] - 22.02).abs() < 1e-5);
}

#[test]
fn long_blocks_are_processed_in_pieces_and_eq_memory_survives_new_chains() {
    let (mut handle, mut core) = new(2, None);
    handle
        .params()
        .set_routes(&[ChannelSource::Left, ChannelSource::Right]);
    let mut profile = EqProfile::flat(Uuid::nil());
    profile.gains[0] = 6.0;
    let id = Uuid::new_v4();
    let eq = |p: &EqProfile| {
        Chains(vec![vec![Effect {
            id,
            processor: Processor::Eq(Box::new(EqProcessor::new(p, 48_000.0))),
            input_gain: 1.0,
            output_gain: 1.0,
        }]])
    };
    handle.set_chains(eq(&profile)).ok().unwrap();
    let frames = MAX_FRAMES * 2 + 100;
    let inputs = Signal {
        left: (0..frames).map(|i| (i as f32 * 0.01).sin()).collect(),
        right: vec![0.0; frames],
        device: vec![],
        pairs: vec![],
    };
    let out = run(&mut core, &inputs, frames, 2);
    let (mut l, mut r) = (inputs.left.clone(), inputs.right.clone());
    EqProcessor::new(&profile, 48_000.0).process(&mut l, &mut r);
    assert_eq!(out[0], l);

    // The same EQ (slot ID) in new chains keeps its memory: the output continues seamlessly.
    handle.set_chains(eq(&profile)).ok().unwrap();
    let next = run(
        &mut core,
        &Signal {
            left: vec![0.0; 8],
            right: vec![0.0; 8],
            device: vec![],
            pairs: vec![],
        },
        8,
        2,
    );
    assert!(next[0].iter().any(|s| *s != 0.0), "filter memory was lost");
}

#[test]
fn the_pair_hook_runs_after_the_effects() {
    let hook: PairHook = Box::new(|pair, l, _r| {
        if pair == 0 {
            l.iter_mut().for_each(|s| *s += 100.0);
        }
    });
    let (handle, mut core) = new(2, Some(hook));
    handle
        .params()
        .set_routes(&[ChannelSource::Left, ChannelSource::Right]);
    let out = run(&mut core, &signal(2), 2, 2);
    assert_eq!(out[0], [101.0, 102.0]);
}
