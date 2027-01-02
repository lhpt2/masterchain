use super::*;
use masterchain_core::eq::EqProfile;

struct Signal {
    left: Vec<f32>,
    right: Vec<f32>,
    device: Vec<Vec<f32>>,
    pairs: Vec<(Vec<f32>, Vec<f32>)>,
    apps: Vec<(Vec<f32>, Vec<f32>)>,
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
    fn app(&self, index: usize, channel: usize) -> Option<&[f32]> {
        self.apps.get(index).and_then(|(l, r)| [l, r].get(channel).map(|c| c.as_slice()))
    }
}

fn signal(frames: usize) -> Signal {
    Signal {
        left: (0..frames).map(|i| (i + 1) as f32).collect(),
        right: (0..frames).map(|i| -((i + 1) as f32)).collect(),
        device: vec![vec![0.5; frames]],
        pairs: vec![],
        apps: vec![],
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
    chains[pair].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Scale(factor))), 1.0, 1.0));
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
fn chains_run_after_routing() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(6, None);
    // The chain on 1/2 sees the routed (swapped, mono) signal – the macOS order.
    handle
        .params()
        .set_routes(&[Right, Mono, Left, Right, Off, Off]);
    handle.params().set_gains(&[1.0, 1.0, 1.0, 1.0, 0.5, 0.5]);
    handle.set_chains(scale_chain(3, 0, 2.0)).ok().unwrap();
    let out = run(&mut core, &signal(2), 2, 6);
    assert_eq!(out[0], [-2.0, -4.0]);
    assert_eq!(out[1], [0.0, 0.0]);
    assert_eq!(out[2], [1.0, 2.0]); // no chain on 3/4
    assert_eq!(out[4], [0.0, 0.0]); // off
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
    apps: vec![],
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
fn pair_inputs_are_mixed_before_the_chain() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(4, None);
    handle.params().set_routes(&[Left, Right, Left, Right]);
    handle.set_chains(scale_chain(2, 0, 10.0)).ok().unwrap();
    let inputs = Signal {
        left: vec![1.0; 2],
        right: vec![2.0; 2],
        device: vec![],
        pairs: vec![(vec![0.1; 2], vec![0.2; 2]), (vec![0.01; 2], vec![0.02; 2])],
    apps: vec![],
    };
    let out = run(&mut core, &inputs, 2, 4);
    assert!((out[0][0] - 11.0).abs() < 1e-5);
    assert!((out[1][0] - 22.0).abs() < 1e-5);
    assert!((out[2][0] - 1.01).abs() < 1e-5); // 3/4: no chain
    assert!((out[3][0] - 2.02).abs() < 1e-5);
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
        Chains(vec![vec![Effect::new(id, Processor::Eq(Box::new(EqProcessor::new(p, 48_000.0))), 1.0, 1.0)]])
    };
    handle.set_chains(eq(&profile)).ok().unwrap();
    let frames = MAX_FRAMES * 2 + 100;
    let inputs = Signal {
        left: (0..frames).map(|i| (i as f32 * 0.01).sin()).collect(),
        right: vec![0.0; frames],
        device: vec![],
        pairs: vec![],
    apps: vec![],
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
        apps: vec![],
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

#[test]
fn effects_have_gain_staging_and_meters() {
    let (mut handle, mut core) = new(2, None);
    handle.params().set_routes(&[ChannelSource::Left, ChannelSource::Right]);
    let effect = Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Scale(0.5))), 2.0, 1.0);
    let stage = effect.stage.clone();
    handle.set_chains(Chains(vec![vec![effect]])).ok().unwrap();
    let ones = Signal { left: vec![1.0; 480], right: vec![1.0; 480], device: vec![], pairs: vec![], apps: vec![] };
    let out = run(&mut core, &ones, 480, 2);
    assert_eq!(out[0][0], 1.0); // ×2 in, ×0.5 by the effect
    assert_eq!(stage.input_peak(), 2.0);
    assert_eq!(stage.output_peak(), 1.0);
    // The effect halves the level: +6 dB after it would match.
    assert!((stage.matching_output_gain_db().unwrap() - 6.02).abs() < 0.01);
    stage.set_gains(1.0, 2.0); // live
    let out = run(&mut core, &ones, 480, 2);
    assert_eq!(out[0][0], 1.0);
    // Without signal the peaks fall by 20 dB per second (here 10 ms).
    let silence = Signal { left: vec![0.0; 480], right: vec![0.0; 480], device: vec![], pairs: vec![], apps: vec![] };
    run(&mut core, &silence, 480, 2);
    let expected = 10f32.powf(-0.01);
    assert!((stage.output_peak() - expected).abs() < 1e-4, "{}", stage.output_peak());
}

#[test]
fn auto_gain_keeps_the_chain_as_loud_as_its_input() {
    let (mut handle, mut core) = new(2, None);
    handle.params().set_routes(&[ChannelSource::Left, ChannelSource::Right]);
    handle.params().set_auto_gain(&[true]);
    handle.set_chains(scale_chain(1, 0, 0.25)).ok().unwrap();
    let ones = Signal { left: vec![0.5; 4800], right: vec![0.5; 4800], device: vec![], pairs: vec![], apps: vec![] };
    for _ in 0..200 {
        run(&mut core, &ones, 4800, 2); // 20 s
    }
    assert!((handle.params().auto_gain_db(0) - 12.04).abs() < 0.1, "{}", handle.params().auto_gain_db(0));
    let out = run(&mut core, &ones, 4800, 2);
    assert!((out[0][4799] - 0.5).abs() < 0.01, "{}", out[0][4799]);
    handle.params().set_auto_gain(&[false]);
    run(&mut core, &ones, 4800, 2);
    assert_eq!(handle.params().auto_gain_db(0), 0.0);
}

fn source(source: usize, gain_left: f32, gain_right: f32) -> MixSource {
    MixSource { source, gain_left, gain_right }
}

#[test]
fn input_mixes_as_routing_sources_with_their_sources_chains_and_gain() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(4, None);
    let mut inputs = signal(3);
    inputs.apps = vec![(vec![0.25; 3], vec![-0.25; 3])];
    let params = handle.params().clone();
    // Source 0: the app (its chain doubles it); source 1: device input 1.
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }, MixInput::Device(0)]);
    // Mix 1: the app (left side at 2×) and the input (only to the right), at 0.5.
    params.set_mix(1, true, 0.5, &[source(0, 2.0, 1.0), source(1, 0.0, 1.0)]);
    params.set_routes(&[Mix { mix: 1, right: false }, Mix { mix: 1, right: true }, Mix { mix: 0, right: false }, Left]);
    let mut chains: Vec<Vec<Effect>> = (0..SOURCE_CHAIN_BASE + 2).map(|_| Vec::new()).collect();
    chains[SOURCE_CHAIN_BASE].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Scale(2.0))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let out = run(&mut core, &inputs, 3, 4);
    assert_eq!(out[0], [0.5; 3]); // 0.25 × 2 (chain) × 2 × 0.5
    assert_eq!(out[1], [0.0; 3]); // (-0.25 × 2 + 0.5) × 0.5
    assert_eq!(out[2], [0.0; 3]); // mix 0 doesn't run
    assert_eq!(out[3], [1.0, 2.0, 3.0]);
    let (l, r) = params.take_mix_meters(1);
    assert_eq!((l, r), (0.5, 0.0));
    assert_eq!(params.take_mix_meters(1), (0.0, 0.0));
}

/// Counts how often it runs.
struct Count(Arc<std::sync::atomic::AtomicUsize>);
impl Plugin for Count {
    fn process(&mut self, _left: &mut [f32], _right: &mut [f32]) {
        self.0.fetch_add(1, Ordering::Relaxed);
    }
}

#[test]
fn a_source_in_two_mixes_runs_its_chain_once() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(4, None);
    let mut inputs = signal(2);
    inputs.apps = vec![(vec![0.5; 2], vec![0.5; 2])];
    let params = handle.params().clone();
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_mix(3, true, 0.5, &[source(0, 1.0, 1.0)]);
    params.set_routes(&[Mix { mix: 0, right: false }, Mix { mix: 0, right: true }, Mix { mix: 3, right: false }, Mix { mix: 3, right: true }]);
    let runs = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let mut chains: Vec<Vec<Effect>> = (0..SOURCE_CHAIN_BASE + 1).map(|_| Vec::new()).collect();
    chains[SOURCE_CHAIN_BASE].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Count(runs.clone()))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let out = run(&mut core, &inputs, 2, 4);
    assert_eq!(runs.load(Ordering::Relaxed), 1);
    assert_eq!(params.take_source_meters(0), (0.5, 0.5));
    assert_eq!(out[0], [0.5; 2]);
    assert_eq!(out[2], [0.25; 2]);
}

#[test]
fn input_mixes_added_to_output_pairs_before_their_chains() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(5, None);
    let params = handle.params().clone();
    params.set_routes(&[Left, Right, Off, Off, Left]);
    let mut inputs = signal(2);
    inputs.device = vec![vec![0.1; 2], vec![0.2; 2]];
    // Device inputs 1/2 as a stereo source, to pairs 1/2 and 5 (mono, odd last channel).
    params.set_sources(&[MixInput::DevicePair(0)]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_mix_outputs(0, 0b10001, 0b10010);
    assert!(handle.set_chains(scale_chain(3, 0, 10.0)).is_ok());
    let out = run(&mut core, &inputs, 2, 5);
    // The mix added to the pair's own signal, both through its chain (× 10), like the Mac's mix.
    assert!((out[0][0] - 11.0).abs() < 1e-4, "{}", out[0][0]);
    assert!((out[1][0] - (-8.0)).abs() < 1e-4, "{}", out[1][0]);
    assert_eq!(out[2], [0.0; 2]);
    assert!((out[4][0] - 1.3).abs() < 1e-5, "{}", out[4][0]); // 1 + 0.1 + 0.2: both sides on it
    // Switched off: gone at once.
    params.set_mix(0, false, 1.0, &[]);
    let out = run(&mut core, &inputs, 2, 5);
    assert_eq!(out[4], [1.0, 2.0]);
}

#[test]
fn the_main_tap_as_a_source_of_a_mix() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(2, None);
    let params = handle.params().clone();
    // The outputs play no tap themselves: only the mix that has it as a source.
    params.set_routes(&[Off, Off]);
    let inputs = signal(2);
    params.set_sources(&[MixInput::Main]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_mix_outputs(0, 0b1, 0b10);
    let _ = &mut handle;
    let out = run(&mut core, &inputs, 2, 2);
    // signal(): left 1, 2 and right -1, -2.
    assert!((out[0][1] - 2.0).abs() < 1e-5, "{}", out[0][1]);
    assert!((out[1][1] + 2.0).abs() < 1e-5, "{}", out[1][1]);
}

#[test]
fn mix_sources_round_trip_and_mix_routes_are_stored_from_128() {
    for input in [MixInput::None, MixInput::App { app: 3, channel: 5 }, MixInput::AppChannel { app: 1, channel: 7 }, MixInput::Device(7), MixInput::DevicePair(2), MixInput::Main, MixInput::Upmix { from: UpmixFrom::App(4), part: 3 }, MixInput::Upmix { from: UpmixFrom::DevicePair(6), part: 2 }, MixInput::Upmix { from: UpmixFrom::Main, part: 1 }] {
        assert_eq!(MixInput::decode(input.encode()), input);
    }
    let source = ChannelSource::Mix { mix: 2, right: true };
    assert_eq!(source.raw(), 133);
    assert_eq!(ChannelSource::from_raw(133), source);
    assert_eq!(ChannelSource::from_raw(127), ChannelSource::Input(63));
}

#[test]
fn the_macs_mix_at_its_own_gain_with_meters() {
    use ChannelSource::*;
    let (handle, mut core) = new(2, None);
    let params = handle.params().clone();
    params.set_routes(&[Left, Right]);
    params.set_main_gain(0.5);
    let out = run(&mut core, &signal(3), 3, 2);
    assert_eq!(out[0], [0.5, 1.0, 1.5]);
    params.set_main_gain(0.0);
    run(&mut core, &signal(3), 3, 2); // ramps down
    let out = run(&mut core, &signal(3), 3, 2);
    assert_eq!(out[1], [0.0; 3]);
}

#[test]
fn a_mix_sources_chain_has_its_automatic_gain_like_a_pairs() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(2, None);
    let params = handle.params().clone();
    let mut inputs = Signal { left: vec![], right: vec![], device: vec![], pairs: vec![], apps: vec![(vec![0.5; 4800], vec![0.5; 4800])] };
    inputs.left = vec![0.0; 4800];
    inputs.right = vec![0.0; 4800];
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_routes(&[Mix { mix: 0, right: false }, Mix { mix: 0, right: true }]);
    let mut chains: Vec<Vec<Effect>> = (0..SOURCE_CHAIN_BASE + 1).map(|_| Vec::new()).collect();
    chains[SOURCE_CHAIN_BASE].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Scale(0.5))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let mut enabled = vec![false; CHAINS];
    enabled[SOURCE_CHAIN_BASE] = true;
    params.set_auto_gain(&enabled);
    for _ in 0..100 {
        run(&mut core, &inputs, 4800, 2);
    }
    let out = run(&mut core, &inputs, 4800, 2);
    // The chain halves it; its automatic gain brings it back to its input's level.
    assert!((out[0][4799] - 0.5).abs() < 0.02, "{}", out[0][4799]);
    assert!((params.auto_gain_db(SOURCE_CHAIN_BASE) - 6.02).abs() < 0.2);
}

#[test]
fn the_stereo_mixs_own_sources_are_added_to_it_before_its_gain() {
    use ChannelSource::*;
    let (handle, mut core) = new(2, None);
    let params = handle.params().clone();
    let mut inputs = signal(3);
    inputs.apps = vec![(vec![0.5; 3], vec![0.25; 3])];
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    params.set_mix(MAIN_MIX, true, 1.0, &[source(0, 2.0, 2.0)]);
    params.set_routes(&[Left, Right]);
    params.set_main_gain(0.5);
    let out = run(&mut core, &inputs, 3, 2);
    // (tap + app × 2) × 0.5
    assert_eq!(out[0], [1.0, 1.5, 2.0]);
    assert_eq!(out[1], [-0.25, -0.75, -1.25]);
}

#[test]
fn balance_of_mixes_and_the_macs_mix() {
    use ChannelSource::*;
    let (handle, mut core) = new(4, None);
    let params = handle.params().clone();
    let mut inputs = signal(2);
    inputs.device = vec![vec![0.5; 2]];
    params.set_sources(&[MixInput::Device(0)]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_mix_balance(0, 1.0, 0.5);
    params.set_main_balance(0.0, 1.0);
    params.set_routes(&[Mix { mix: 0, right: false }, Mix { mix: 0, right: true }, Left, Right]);
    let out = run(&mut core, &inputs, 2, 4);
    assert_eq!(out[0], [0.5; 2]);
    assert_eq!(out[1], [0.25; 2]);
    assert_eq!(out[2], [0.0; 2]);
    assert_eq!(out[3], [-1.0, -2.0]);
}

#[test]
fn captured_applications_have_meters_also_when_no_mix_takes_them() {
    let (handle, mut core) = new(2, None);
    let params = handle.params().clone();
    let mut inputs = signal(2);
    inputs.apps = vec![(vec![0.3; 2], vec![-0.6; 2])];
    run(&mut core, &inputs, 2, 2);
    assert_eq!(params.take_app_meters(0), (0.3, 0.6));
    assert_eq!(params.take_app_meters(0), (0.0, 0.0));
}

#[test]
fn an_input_mix_runs_its_own_chain_on_the_sum_of_its_sources_before_its_gain() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(2, None);
    let mut inputs = signal(2);
    inputs.apps = vec![(vec![0.25; 2], vec![0.25; 2])];
    let params = handle.params().clone();
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    // Mix 2: the app twice as loud, at 0.5; its chain doubles the sum.
    params.set_mix(2, true, 0.5, &[source(0, 2.0, 2.0)]);
    params.set_routes(&[Mix { mix: 2, right: false }, Mix { mix: 2, right: true }]);
    let mut chains: Vec<Vec<Effect>> = (0..CHAINS).map(|_| Vec::new()).collect();
    chains[MIX_CHAIN_BASE + 2].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Scale(2.0))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let out = run(&mut core, &inputs, 2, 2);
    assert_eq!(out[0], [0.5; 2]); // 0.25 × 2 × 2 (the mix's chain) × 0.5
    assert_eq!(out[1], [0.5; 2]);
    assert_eq!(params.take_mix_meters(2), (0.5, 0.5));
}

#[test]
fn the_stereo_mix_runs_its_own_chain_before_its_gain_with_its_own_sources() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(2, None);
    let mut inputs = signal(2); // captured: L 1, 2; R -1, -2
    inputs.apps = vec![(vec![0.5; 2], vec![0.5; 2])];
    let params = handle.params().clone();
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    // The stereo mix's own source (an application with settings of its own).
    params.set_mix(MAIN_MIX, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_main_gain(0.5);
    params.set_routes(&[Left, Right]);
    let mut chains: Vec<Vec<Effect>> = (0..CHAINS).map(|_| Vec::new()).collect();
    chains[MIX_CHAIN_BASE + MAIN_MIX].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Scale(2.0))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let out = run(&mut core, &inputs, 2, 2);
    assert_eq!(out[0], [1.5, 2.5]); // (captured + 0.5) × 2 (its chain) × 0.5
    assert_eq!(out[1], [-0.5, -1.5]);
}

#[test]
fn a_mix_plays_swapped_on_the_pairs_chosen() {
    use ChannelSource::*;
    let (handle, mut core) = new(4, None);
    let mut inputs = signal(2);
    inputs.apps = vec![(vec![0.25; 2], vec![-0.5; 2])];
    let params = handle.params().clone();
    params.set_routes(&[Off, Off, Off, Off]);
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_mix_outputs(0, 0b1001, 0b0110); // on 1/2, swapped on 3/4
    let out = run(&mut core, &inputs, 2, 4);
    assert_eq!(out[0], [0.25; 2]);
    assert_eq!(out[1], [-0.5; 2]);
    assert_eq!(out[2], [-0.5; 2]);
    assert_eq!(out[3], [0.25; 2]);
}

#[test]
fn single_channels_of_an_application_as_sources() {
    use ChannelSource::*;
    let (handle, mut core) = new(4, None);
    let mut inputs = signal(1);
    inputs.apps = vec![(vec![0.25], vec![-0.5])];
    let params = handle.params().clone();
    params.set_routes(&[Off, Off, Off, Off]);
    // Its second channel alone (mono), and a pair from it (no third: the second again).
    params.set_sources(&[MixInput::AppChannel { app: 0, channel: 1 }, MixInput::App { app: 0, channel: 1 }]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_mix(1, true, 1.0, &[source(1, 1.0, 1.0)]);
    params.set_mix_outputs(0, 0b1, 0);
    params.set_mix_outputs(1, 0b100, 0b1000);
    let out = run(&mut core, &inputs, 1, 4);
    assert_eq!(out, [[-0.5], [0.0], [-0.5], [-0.5]]);
}

#[test]
fn a_mix_s_sides_go_where_they_are_set_on_each_pair() {
    use ChannelSource::*;
    let (handle, mut core) = new(2, None);
    let mut inputs = signal(1);
    inputs.apps = vec![(vec![0.25], vec![-0.5])];
    let params = handle.params().clone();
    params.set_routes(&[Off, Off]);
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    params.set_mix(0, true, 1.0, &[source(0, 1.0, 1.0)]);
    // Its left on both channels, its right nowhere.
    params.set_mix_outputs(0, 0b11, 0);
    let out = run(&mut core, &inputs, 1, 2);
    assert_eq!(out[0], [0.25]);
    assert_eq!(out[1], [0.25]);
}

#[test]
fn dry_wet_blends_an_effect_with_its_input() {
    let mut effect = Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Scale(3.0))), 1.0, 1.0);
    effect.stage.set_mix(0.5);
    let (mut l, mut r) = (vec![1.0f32; 4], vec![-1.0f32; 4]);
    effect.process(&mut l, &mut r, 4.0 / 48_000.0);
    assert_eq!(l, [2.0; 4]); // half of 3, half of 1
    assert_eq!(r, [-2.0; 4]);
    effect.stage.set_mix(0.0);
    let (mut l, mut r) = (vec![1.0f32; 4], vec![1.0f32; 4]);
    effect.process(&mut l, &mut r, 4.0 / 48_000.0);
    assert_eq!(l, [1.0; 4]);
}

#[test]
fn the_dry_signal_follows_the_effect_s_latency() {
    // An effect that passes the signal through two frames late.
    struct Late(Vec<f32>, Vec<f32>);
    impl Plugin for Late {
        fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
            for (side, buffer) in [(left, &mut self.0), (right, &mut self.1)] {
                buffer.extend_from_slice(side);
                for (i, s) in side.iter_mut().enumerate() {
                    *s = buffer[i];
                }
                buffer.drain(..side.len());
            }
        }
    }
    let mut effect = Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Late(vec![0.0; 2], vec![0.0; 2]))), 1.0, 1.0);
    effect.stage.set_mix(0.5);
    effect.stage.set_latency(2);
    effect.prepare_latency();
    let (mut l, mut r) = (vec![1.0, 2.0, 3.0, 4.0], vec![0.0; 4]);
    effect.process(&mut l, &mut r, 4.0 / 48_000.0);
    // Dry and wet both two frames late: they add up to the signal, delayed.
    assert_eq!(l, [0.0, 0.0, 1.0, 2.0]);
}

#[test]
fn a_sources_input_gain_comes_before_its_chain() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(2, None);
    let mut inputs = signal(3);
    inputs.apps = vec![(vec![0.25; 3], vec![0.25; 3])];
    let params = handle.params().clone();
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    params.set_source_gains(&[2.0]);
    params.set_mix(1, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_routes(&[Mix { mix: 1, right: false }, Mix { mix: 1, right: true }]);
    let mut chains: Vec<Vec<Effect>> = (0..SOURCE_CHAIN_BASE + 1).map(|_| Vec::new()).collect();
    // A chain that only adds: a gain after it would scale the added part too.
    chains[SOURCE_CHAIN_BASE].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Add(0.5))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let out = run(&mut core, &inputs, 3, 2);
    assert_eq!(out[0], [1.0; 3]); // 0.25 × 2, then + 0.5
    // Back to 1 (and a bad value counts as 1).
    params.set_source_gains(&[f32::NAN]);
    let out = run(&mut core, &inputs, 3, 2);
    assert_eq!(out[0], [0.75; 3]);
}

/// Adds a constant.
struct Add(f32);
impl Plugin for Add {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        for s in left.iter_mut().chain(right.iter_mut()) {
            *s += self.0;
        }
    }
}

#[test]
fn pairs_have_their_loudness() {
    let (handle, mut core) = new(2, None);
    handle.params().set_routes(&[ChannelSource::Left, ChannelSource::Right]);
    handle.params().set_sample_rate(48_000.0);
    let amplitude = 10f32.powf(-23.0 / 20.0);
    assert_eq!(handle.params().pair_loudness(0), (None, None));
    // 3 s of a 1 kHz sine at -23 dBFS: -23 LUFS (blocks of 1024 frames, the phase goes on).
    for block in 0..141 {
        let offset = block * 1024;
        let samples: Vec<f32> = (0..1024)
            .map(|i| amplitude * (2.0 * std::f32::consts::PI * 1000.0 * (offset + i) as f32 / 48_000.0).sin())
            .collect();
        let inputs = Signal { left: samples.clone(), right: samples, device: vec![], pairs: vec![], apps: vec![] };
        run(&mut core, &inputs, 1024, 2);
    }
    let (momentary, short) = handle.params().pair_loudness(0);
    assert!((short.unwrap() + 23.0).abs() < 0.2, "{short:?}");
    assert!((momentary.unwrap() + 23.0).abs() < 0.2, "{momentary:?}");
    assert_eq!(handle.params().mix_loudness(0), (None, None));
    // The sine's RMS: its amplitude / √2.
    let rms = handle.params().rms();
    assert!((rms[0] - amplitude / 2f32.sqrt()).abs() < 0.002, "{rms:?}");
    assert_eq!(handle.params().mix_rms(0), (0.0, 0.0));
}

#[test]
fn a_pair_in_mono_and_a_source_inverted() {
    let (handle, mut core) = new(2, None);
    handle.params().set_routes(&[ChannelSource::Left, ChannelSource::Right]);
    let inputs = Signal { left: vec![1.0; 4], right: vec![0.0; 4], device: vec![], pairs: vec![], apps: vec![] };
    assert_eq!(run(&mut core, &inputs, 4, 2)[1], [0.0; 4]);
    handle.params().set_mono_pairs(1);
    let out = run(&mut core, &inputs, 4, 2);
    assert_eq!(out[0], [0.5; 4]);
    assert_eq!(out[1], [0.5; 4]);
    // A mono output: its left side only, at its level (also over the check).
    handle.params().set_mono_outputs(1);
    let out = run(&mut core, &inputs, 4, 2);
    assert_eq!(out[0], [1.0; 4]);
    assert_eq!(out[1], [1.0; 4]);
    let right_only = Signal { left: vec![0.0; 4], right: vec![1.0; 4], device: vec![], pairs: vec![], apps: vec![] };
    assert_eq!(run(&mut core, &right_only, 4, 2)[0], [0.0; 4]);
    handle.params().set_mono_outputs(0);
    // A negative source gain is kept (its polarity inverted), not clamped to silence.
    handle.params().set_source_gains(&[-1.0]);
    assert_eq!(f32::from_bits(handle.params().source_gains[0].load(Ordering::Relaxed)), -1.0);
}

#[test]
fn the_safety_mute_silences_a_pair_that_goes_far_too_loud() {
    let (handle, mut core) = new(4, None);
    handle.params().set_routes(&[ChannelSource::Left, ChannelSource::Right, ChannelSource::Left, ChannelSource::Right]);
    handle.params().set_gains(&[1.0, 1.0, 0.1, 0.1]);
    handle.params().set_safety_limit(2.0); // +6 dBFS
    let loud = Signal { left: vec![4.0; 4], right: vec![0.5; 4], device: vec![], pairs: vec![], apps: vec![] };
    let out = run(&mut core, &loud, 4, 4);
    // 1/2 went over: silent, already in this block; 3/4 (quieter) plays on.
    assert_eq!(out[0], [0.0; 4]);
    assert_eq!(out[1], [0.0; 4]);
    assert_eq!(out[2], [0.4; 4]);
    assert_eq!(handle.params().safety_tripped(), 1);
    // It stays silent with a quiet signal, until reset.
    let quiet = Signal { left: vec![0.5; 4], right: vec![0.5; 4], device: vec![], pairs: vec![], apps: vec![] };
    assert_eq!(run(&mut core, &quiet, 4, 4)[0], [0.0; 4]);
    handle.params().reset_safety(1);
    assert_eq!(run(&mut core, &quiet, 4, 4)[0], [0.5; 4]);
}

#[test]
fn a_post_fader_chain_hears_the_pair_at_its_post_gain() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(2, None);
    let inputs = signal(2); // captured: L 1, 2; R -1, -2
    let params = handle.params().clone();
    params.set_routes(&[Left, Right]);
    params.set_gains(&[0.5, 0.5]);
    params.set_post_gains(&[0.5, 1.0]);
    let mut chains: Vec<Vec<Effect>> = (0..CHAINS).map(|_| Vec::new()).collect();
    chains[POST_CHAIN_BASE].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Add(0.5))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let out = run(&mut core, &inputs, 2, 2);
    assert_eq!(out[0], [1.5, 2.0]); // (x × 0.5 (volume) × 0.5 + 0.5) / 0.5
    assert_eq!(out[1], [0.0, -0.5]); // x × 0.5 + 0.5
}

#[test]
fn the_brickwall_limiter_keeps_every_sample_under_its_ceiling() {
    use ChannelSource::*;
    let (handle, mut core) = new(2, None);
    let inputs = signal(2); // captured: L 1, 2; R -1, -2
    let params = handle.params().clone();
    params.set_routes(&[Left, Right]);
    params.set_limits(&[0.5]);
    let out = run(&mut core, &inputs, 2, 2);
    assert!(out[0].iter().chain(out[1].iter()).all(|s| s.abs() <= 0.5));
    assert_eq!(out[0][0], 0.5);
    params.set_limits(&[0.0]);
    let out = run(&mut core, &inputs, 2, 2);
    assert_eq!(out[0], [1.0, 2.0]);
}

#[test]
fn a_mix_plays_into_another_after_its_fader() {
    use ChannelSource::*;
    let (handle, mut core) = new(2, None);
    let mut inputs = signal(2);
    inputs.apps = vec![(vec![0.5; 2], vec![0.5; 2])];
    let params = handle.params().clone();
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    // Mix 2 (at 0.5) into mix 1 (at 1.0), which comes first in the mixes' numbering.
    params.set_mix(2, true, 0.5, &[source(0, 1.0, 1.0)]);
    params.set_mix(1, true, 1.0, &[source(0, 1.0, 1.0)]);
    params.set_mix_into(2, 1 << 2, 1 << 3);
    params.set_mix_order(&[2, 1]);
    params.set_routes(&[Mix { mix: 1, right: false }, Mix { mix: 1, right: true }]);
    let out = run(&mut core, &inputs, 2, 2);
    assert_eq!(out[0], [0.75; 2]); // 0.5 + 0.5 × 0.5
    // No longer into it: its own sources only.
    params.set_mix_into(2, 0, 0);
    let out = run(&mut core, &inputs, 2, 2);
    assert_eq!(out[0], [0.5; 2]);
}

#[test]
fn a_mix_post_fader_chain_runs_after_its_gain() {
    use ChannelSource::*;
    let (mut handle, mut core) = new(2, None);
    let mut inputs = signal(2);
    inputs.apps = vec![(vec![0.5; 2], vec![0.5; 2])];
    let params = handle.params().clone();
    params.set_sources(&[MixInput::App { app: 0, channel: 0 }]);
    params.set_mix(1, true, 0.5, &[source(0, 1.0, 1.0)]);
    params.set_routes(&[Mix { mix: 1, right: false }, Mix { mix: 1, right: true }]);
    let mut chains: Vec<Vec<Effect>> = (0..CHAINS).map(|_| Vec::new()).collect();
    chains[MIX_POST_CHAIN_BASE + 1].push(Effect::new(Uuid::new_v4(), Processor::Plugin(Box::new(Add(0.5))), 1.0, 1.0));
    assert!(handle.set_chains(Chains(chains)).is_ok());
    let out = run(&mut core, &inputs, 2, 2);
    assert_eq!(out[0], [0.75; 2]); // 0.5 × 0.5 + 0.5
}

#[test]
fn an_upmix_splits_the_lows_off_into_the_lfe() {
    let rate = 48_000.0;
    let n = 4800;
    // Steady (0 Hz): all in the LFE (the mid), nothing left in L, R or C.
    let part = |p: usize, l: f32, r: f32| {
        let mut upmix = Upmix::default();
        let (mut a, mut b) = (vec![l; n], vec![r; n]);
        upmix.part(p, &UpmixSettings::default(), rate, &mut a, &mut b);
        (a[n - 1], b[n - 1])
    };
    assert!((part(3, 0.5, 0.3).0 - 0.4).abs() < 1e-3);
    for p in 0..3 {
        assert!(part(p, 0.5, 0.3).0.abs() < 1e-3);
    }
    // 2 kHz: the same on both sides – all in the center (as loud as on both), none in L or R.
    let n = 24_000;
    let tone: Vec<f32> = (0..n).map(|i| (2.0 * std::f32::consts::PI * 2000.0 * i as f32 / rate as f32).sin()).collect();
    let peak = |p: usize, right: f32| {
        let mut upmix = Upmix::default();
        let (mut a, mut b) = (tone.clone(), tone.iter().map(|s| s * right).collect::<Vec<_>>());
        for (x, y) in a.chunks_mut(256).zip(b.chunks_mut(256)) {
            upmix.part(p, &UpmixSettings::default(), rate, x, y);
        }
        a[n * 9 / 10..].iter().fold(0f32, |m, s| m.max(s.abs()))
    };
    assert!((peak(2, 1.0) - 1.414).abs() < 0.03, "{}", peak(2, 1.0));
    assert!(peak(0, 1.0) < 0.02);
    assert!(peak(1, 1.0) < 0.02);
    assert!(peak(3, 1.0) < 0.01);
    // Only on the left: stays left, nothing in the center.
    assert!((peak(0, 0.0) - 1.0).abs() < 0.02);
    assert!(peak(2, 0.0) < 0.01);
    // Opposite phases (wide): not the center.
    assert!(peak(2, -1.0) < 0.01);
    // Full range: L keeps its lows; the LFE louder by its gain.
    let mut upmix = Upmix::default();
    let full = UpmixSettings { full_range: true, lfe_gain: 2.0, ..UpmixSettings::default() };
    let (mut a, mut b) = (vec![0.5; 4800], vec![0.0; 4800]);
    upmix.part(0, &full, rate, &mut a, &mut b);
    assert!((a[4799] - 0.5).abs() < 1e-3);
    // The bands add up flat (allpasses, no ripple): an impulse keeps its energy.
    let mut bands = Upmix::default();
    let (mut a, mut b) = (vec![0f32; 48_000], vec![0f32; 48_000]);
    a[0] = 1.0;
    bands.part(0, &full, rate, &mut a, &mut b);
    let energy: f32 = a.iter().map(|s| s * s).sum();
    assert!((energy - 1.0).abs() < 0.01, "{energy}");
    let mut lfe = Upmix::default();
    let (mut a, mut b) = (vec![0.5; 4800], vec![0.5; 4800]);
    lfe.part(3, &full, rate, &mut a, &mut b);
    assert!((a[4799] - 1.0).abs() < 1e-3);
}

