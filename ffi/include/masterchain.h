/*
 * MasterChain's Rust foundation (crate masterchain-ffi) for the macOS app.
 *
 * Functions marked "audio thread" are real-time safe: no allocation, no blocking.
 * No function panics across this boundary.
 */
#ifndef MASTERCHAIN_H
#define MASTERCHAIN_H

#include <stddef.h>
#include <stdint.h>
/* ysfx's own C API (ThirdParty/ysfx/include, copied next to this file): the app uses it on
 * the instances mc_jsfx_handle returns. */
#include "ysfx.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Sets a JSFX instance's `gfx_ext_flags` for its following @gfx runs: 1 while its graphics are
 * shown embedded in a small place (mixer slots, like REAPER's track and mixer panels), 0 in a
 * window. Main thread. */
void mc_ysfx_gfx_set_ext_flags(ysfx_t *fx, uint32_t flags);

/* The library's version (static string). */
const char *mc_version(void);

/* --- 10-band EQ --------------------------------------------------------------------------- */

typedef struct McEq McEq;

/* A new EQ. gains/qs: 10 values each (NULL: 0 dB / default Q); preamp in dB. Free with
 * mc_eq_free. */
McEq *mc_eq_new(const double *gains, const double *qs, double preamp_db, double sample_rate);

/* New settings (main thread); the audio thread takes them over, keeping the filter memory. */
void mc_eq_update(McEq *eq, const double *gains, const double *qs, double preamp_db, double sample_rate);

/* Filters `frames` samples of each channel in place (audio thread). */
void mc_eq_process(McEq *eq, float *left, float *right, size_t frames);

/* Releases the app's handle; chains that still use the EQ keep it until they are replaced. */
void mc_eq_free(McEq *eq);

/* The EQ's response in dB, its preamp included, at `count` frequencies (into `out`): its curve.
 * `gains`/`qs`: `bands` values each (NULL or missing bands: flat, default Q). */
void mc_eq_curve(const double *gains, const double *qs, size_t bands, double preamp, double sample_rate,
                 const double *frequencies, double *out, size_t count);

/* A volume slider's level (0…1) as a linear gain: squared (0.5 ≈ -12 dB). */
float mc_volume_gain(double level);

/* --- Effect chains ------------------------------------------------------------------------
 * Per effect: its gain staging and meters (a stage the app keeps and reads), and what it is –
 * an EQ or JSFX effect of this library, or the app's own processing (Audio Units). */

typedef struct McStage McStage;

/* A stage with these gains (dB). Free with mc_stage_free. */
McStage *mc_stage_new(double input_db, double output_db);
/* The gains before and after the effect, in dB (any thread, live). */
void mc_stage_set_gains(McStage *stage, double input_db, double output_db);
/* Dry/wet, 0 (only the dry input) … 1 (only the effect), before the output gain. Live. */
void mc_stage_set_mix(McStage *stage, double wet);
/* The effect's latency in frames: its dry signal is delayed as much, so dry and wet line up.
 * Set it before the chain is handed over (mc_engine_set_chains makes the delay line then). */
void mc_stage_set_latency(McStage *stage, uint32_t frames);
/* Peaks after the input gain and after the output gain (linear, falling 20 dB/s). */
float mc_stage_input_peak(McStage *stage);
float mc_stage_output_peak(McStage *stage);
/* The output gain (dB) that makes the effect as loud as its input; false while no signal. */
bool mc_stage_matching_output_gain_db(McStage *stage, double *db);
void mc_stage_free(McStage *stage);

/* The app's own processing: a stereo block in place (audio thread). */
typedef void (*McProcess)(void *context, float *left, float *right, size_t frames);
/* Called once no chain uses `context` any more (main thread). */
typedef void (*McRelease)(void *context);

typedef struct McChains McChains;

/* Empty chains for `pairs` pairs (main thread), handed over with mc_engine_set_chains. */
McChains *mc_chains_new(size_t pairs);
/* Append an effect to a pair's chain; stage NULL: unity gains, no meters to read. */
void mc_chains_add_eq(McChains *chains, size_t pair, McEq *eq, McStage *stage);
/* (McJsfx: see JSFX below.) */
struct McJsfx;
void mc_chains_add_jsfx(McChains *chains, size_t pair, struct McJsfx *jsfx, McStage *stage);
/* (McClap: see CLAP below.) */
struct McClap;
void mc_chains_add_clap(McChains *chains, size_t pair, struct McClap *clap, McStage *stage);
/* `release(context)` runs once the chains no longer use it (also right away if it can't be
 * added). */
void mc_chains_add_external(McChains *chains, size_t pair, McProcess process, McRelease release,
                            void *context, McStage *stage);
/* Chains that weren't handed over. */
void mc_chains_free(McChains *chains);

/* --- Shared engine ------------------------------------------------------------------------
 * Per I/O cycle: routing per output channel (L, R, L+R of the stereo mix, or a device input),
 * each pair's effect chain (with optional automatic gain), volume (ramped) – the same as on
 * Linux. */

typedef struct McEngine McEngine;

/* A channel inside a (possibly interleaved) buffer: `frames` samples `stride` floats apart.
 * data NULL: no such channel (silence). */
typedef struct {
    const float *data;
    size_t stride;
    size_t frames;
} McInput;

typedef struct {
    float *data;
    size_t stride;
    size_t frames;
} McOutput;

/* Called per pair after its chain, on its two channels (audio thread); usually NULL. */
typedef void (*McPairChain)(void *context, size_t pair, float *left, float *right, size_t frames);

/* An engine for `channels` output channels. `chain` (NULL: none) is called for every pair
 * with its own chain; `context` must stay valid until mc_engine_free. */
McEngine *mc_engine_new(size_t channels, McPairChain chain, void *context);

/* The effect chains (main thread); takes `chains` over. The chains they replace are freed on
 * a later call or with the engine (releasing the app's effects in them). */
void mc_engine_set_chains(McEngine *engine, McChains *chains);

/* The device's sample rate (meters' and loudness' timing). Live. */
void mc_engine_set_sample_rate(McEngine *engine, double rate);

/* Per pair: automatic gain compensation for its whole chain. Live. */
void mc_engine_set_auto_gain(McEngine *engine, const bool *enabled, size_t count);

/* The correction the automatic gain applies to a pair right now, in dB. */
double mc_engine_auto_gain_db(McEngine *engine, size_t pair);

/* The Mac's mix (the captured stereo sum: applications in no input mix): linear gain before
 * the routing (volume, mute), live. */
void mc_engine_set_main_gain(McEngine *engine, float gain);
/* Balance (linear gains of left and right) of input mix `mix`, or (mix = SIZE_MAX) of the Mac's
 * mix. Live. */
void mc_engine_set_balance(McEngine *engine, size_t mix, float left, float right);
/* Nested mixes: the mixes a mix plays into (a bit per mix), after its fader, before their
 * chains; and the order the mixes are worked out in (one playing into another before it). Live. */
/* Where mix `mix`'s sides play into the other mixes: per side, mix m's left bit 2m, its right
 * bit 2m + 1 (low and high 64 bits each), after its fader. Live. */
void mc_engine_set_mix_into(McEngine *engine, size_t mix, uint64_t left_low, uint64_t left_high,
                            uint64_t right_low, uint64_t right_high);
void mc_engine_set_mix_order(McEngine *engine, const uint8_t *order, size_t count);
/* The channels of a captured application that played since the last call (bit n: channel n). */
uint32_t mc_engine_take_app_channels(McEngine *engine, size_t app);
/* A captured application's peaks (as captured: `apps` of mc_engine_process) since the last
 * call. */
void mc_engine_take_app_meters(McEngine *engine, size_t app, float *left, float *right);

/* Source per output channel as stored (0 off, 1 L, 2 R, 3 L+R, 64 + n: input n (n < 64),
 * 128 + 2m: input mix m's left, 129 + 2m its right). Live. */
void mc_engine_set_routes(McEngine *engine, const uint8_t *routes, size_t count);


/* Linear gain per output channel; channels without an entry play at 1. Live. */
void mc_engine_set_gains(McEngine *engine, const float *gains, size_t count);

/* Per output channel: the linear gain its pair's post-fader chain hears it at (undone after
 * it) – the level the interface sets itself, where it does; 1 without an entry. Live. */
void mc_engine_set_post_gains(McEngine *engine, const float *gains, size_t count);

/* Whether the mix sources' RMS and loudness are measured (after their chains). Live. */
void mc_engine_set_source_detail(McEngine *engine, bool on);
/* Where upmixes (kinds 6-8 of McSourceInput) split off their LFE (Hz, 40-250). Live. */
void mc_engine_set_upmix_crossover(McEngine *engine, double hz);
/* Upmixes: the center's and the LFE's level (dB, -24 to +24); L and R full range (not
 * high-passed). Live. */
void mc_engine_set_upmix_levels(McEngine *engine, double center_db, double lfe_db, bool full_range);
/* A mix source's RMS level after its chain (linear), and its loudness (LUFS; NaN: none). */
void mc_engine_source_rms(McEngine *engine, size_t source, float *left, float *right);
void mc_engine_source_loudness(McEngine *engine, size_t source, float *momentary, float *short_term);

/* Per output pair: a brickwall limiter's ceiling (linear; 0 or no entry: off), after the volume
 * and before the post-fader chain (after it with mc_engine_set_limit_after_post): no sample
 * goes over it. Live. */
void mc_engine_set_limits(McEngine *engine, const float *ceilings, size_t count);
void mc_engine_set_limit_after_post(McEngine *engine, bool after);

/* --- Input mixes: applications captured on their own and device inputs ("mix sources"),
 * each run once per block through its own effect chain (index MC_SOURCE_CHAIN_BASE + source in
 * the chains) – a source in several mixes isn't run twice; each mix adds up its sources with
 * their gains and applies its own. Mixes play where the routing takes them (sources 128 + 2m /
 * 129 + 2m) and on the output pairs chosen – always through the pairs' chains. */

#define MC_MAX_MIXES 64
#define MC_MAX_MIX_SOURCES 64
#define MC_MAX_SOURCES 64
#define MC_SOURCE_CHAIN_BASE 64
/* Input mix m's own effect chain: index MC_MIX_CHAIN_BASE + m in the chains; it runs on the sum
 * of the mix's sources, before its pan and gain. The stereo mix's (MC_MIX_CHAIN_BASE +
 * MC_MAIN_MIX) runs on the whole stereo mix (what was captured and its own sources), before its
 * gain and balance. */
#define MC_MIX_CHAIN_BASE 128
/* Output pair p's post-fader chain: index MC_POST_CHAIN_BASE + p; it runs after the pair's
 * volume, on what goes out, heard at the pair's post gains (mc_engine_set_post_gains). */
#define MC_POST_CHAIN_BASE 193
/* All chains: the pairs', the mix sources', the input mixes', the stereo mix's, the post-fader. */
/* Input mix m's post-fader chain: index MC_MIX_POST_CHAIN_BASE + m; after its gain and balance. */
#define MC_MIX_POST_CHAIN_BASE 257
#define MC_CHAINS 321
#define MC_MAX_APPS 32
/* Channels taken of each captured application (`apps` of mc_engine_process). */
#define MC_MAX_APP_CHANNELS 16
/* The stereo mix's own sources (applications in no input mix with settings of their own): a
 * mix like the others (mc_engine_set_mix with this index), added to the captured stereo mix
 * before its gain. */
#define MC_MAIN_MIX 16

/* kind: 0 none, 1 channels `channel` and `channel` + 1 of captured application `index`
 * (stereo; the first again if there is no second), 2 device input `index` (mono), 3 device
 * inputs `index` and `index` + 1 (stereo), 4 what the main tap captures (everything that plays
 * in no mix of its own; `index` unused), 5 channel `channel` of captured application `index`
 * (mono), 6-8 part `channel` (0 L, 1 R, 2 C, 3 LFE; mono) of an upmix of captured application
 * `index`'s first two channels (6), of device inputs `index` and `index` + 1 (7), of the main
 * tap (8). */
typedef struct {
    uint8_t kind;
    uint32_t index;
    uint32_t channel;
} McSourceInput;

/* The mix sources (at most MC_MAX_SOURCES). Live. */
void mc_engine_set_sources(McEngine *engine, const McSourceInput *sources, size_t count);

/* Per mix source (as in mc_engine_set_sources): linear gain before its chain (negative: its
 * polarity inverted). Live. */
void mc_engine_set_source_gains(McEngine *engine, const float *gains, size_t count);

/* A source in a mix: its index in mc_engine_set_sources, linear gains to the mix's left and
 * right. */
typedef struct {
    uint32_t source;
    float gain_left;
    float gain_right;
} McMixSource;

/* A mix of more channels is several of these (a lane per pair or per channel), set up alike.
 * Live. */
void mc_engine_set_mix(McEngine *engine, size_t mix, bool active, float gain,
                       const McMixSource *sources, size_t count);
/* The output channels a mix's sides are added to (bit n: channel n; low and high 64 bits each),
 * before their pairs' chains (like the Mac's mix). Live. */
void mc_engine_set_mix_outputs(McEngine *engine, size_t mix, uint64_t left_low, uint64_t left_high,
                               uint64_t right_low, uint64_t right_high);


/* A mix source's peaks after its chain since the last call (linear). */
void mc_engine_take_source_meters(McEngine *engine, size_t source, float *left, float *right);

/* The mix's peaks since the last call (linear). */
void mc_engine_take_mix_meters(McEngine *engine, size_t mix, float *left, float *right);

/* Safety mute: an output pair whose level (after its volume) goes above `limit` (linear; 0: off)
 * goes silent at once and stays so until reset; which did, a bit per pair. Live / main thread. */
void mc_engine_set_safety_limit(McEngine *engine, float limit);
uint64_t mc_engine_safety_tripped(McEngine *engine);
void mc_engine_reset_safety(McEngine *engine, uint64_t pairs);

/* Output pairs played in mono, (L + R) / 2 on both after their chains: a bit per pair (pairs
 * from 64 on can't be). Live. */
void mc_engine_set_mono_pairs(McEngine *engine, uint64_t pairs);

/* Output pairs that are mono outputs: their left side only (on both) after their chains: a bit
 * per pair (from 64 on they can't be). Live. */
void mc_engine_set_mono_outputs(McEngine *engine, uint64_t pairs);

/* RMS levels (linear, over about 300 ms): every output channel's after its volume (into `rms`,
 * at most `count`; returns how many), a mix's after its gain. Main thread. */
size_t mc_engine_channel_rms(McEngine *engine, float *rms, size_t count);
void mc_engine_mix_rms(McEngine *engine, size_t mix, float *left, float *right);

/* Loudness (EBU R 128, K-weighted) in LUFS: momentary (400 ms) and short-term (3 s); NaN while
 * silent. An output pair's after its volume, a mix's after its gain. Main thread. */
void mc_engine_pair_loudness(McEngine *engine, size_t pair, float *momentary, float *short_term);
void mc_engine_mix_loudness(McEngine *engine, size_t mix, float *momentary, float *short_term);

/* Every output channel's peak (after its volume) since the last call (linear), into `peaks`
 * (at most `count`); returns how many it wrote. Main thread. */
size_t mc_engine_take_channel_meters(McEngine *engine, float *peaks, size_t count);

/* One I/O cycle (audio thread). `apps`: the captured applications, MC_MAX_APP_CHANNELS entries
 * each (null data for the channels one doesn't have; app_count ≤ MC_MAX_APPS). Output channels beyond the engine's are
 * silenced. */
void mc_engine_process(McEngine *engine, McInput left, McInput right,
                       const McInput *device, size_t device_count,
                       const McInput *apps, size_t app_count,
                       const McOutput *outputs, size_t output_count, size_t frames);

void mc_engine_free(McEngine *engine);

/* --- Clock bridge -------------------------------------------------------------------------
 * Hands the engine's output to an interface with its own clock (docs/OWN_AGGREGATE.md): a
 * lock-free ring and an adaptive resampler that follows the drift. `now`: host time in seconds,
 * the same clock on both sides. */
typedef struct McBridgeIn McBridgeIn;
typedef struct McBridgeOut McBridgeOut;
typedef struct McBridgeStats McBridgeStats;

/* `target_frames`: the fill kept, in engine frames. `poly`: cubic instead of sinc. */
bool mc_bridge_new(size_t channels, double engine_rate, double device_rate, size_t target_frames, bool poly,
                   McBridgeIn **input, McBridgeOut **output, McBridgeStats **stats);
/* Engine's audio thread: `frames` interleaved frames. */
void mc_bridge_write(McBridgeIn *bridge, const float *samples, size_t frames, size_t channels, double now);
/* Interface's audio thread: fills `frames` interleaved frames. */
void mc_bridge_read(McBridgeOut *bridge, float *samples, size_t frames, size_t channels, double now);
void mc_bridge_stats(const McBridgeStats *stats, uint64_t *fill, uint64_t *overruns, uint64_t *underruns, int64_t *ppm);
/* Once neither audio thread uses them; NULL allowed. */
void mc_bridge_free(McBridgeIn *input, McBridgeOut *output, McBridgeStats *stats);

/* --- JSFX ---------------------------------------------------------------------------------
 * Loading, sliders and audio as on Linux. Plugin info, presets, state and graphics through
 * ysfx's C API on mc_jsfx_handle (main thread); the audio thread only runs mc_jsfx_process. */

typedef struct McJsfx McJsfx;

/* Finds the JSFX plugins in `folders` (separated by newlines; recursive, at most `max_files`
 * files looked at). One line per plugin, fields separated by tabs: path, name, folder (relative
 * to its search folder), tags (separated by spaces), visible sliders, then 0/1 for graphics,
 * MIDI only, instrument. Sorted by folder and name. Free with mc_string_free; NULL on failure. */
char *mc_jsfx_scan(const char *folders, size_t max_files);

/* REAPER preset libraries (.rpl), read and written here only. Their values cross as text, one
 * line each: the library's name, then per preset its sliders ("index=value", separated by
 * spaces), a tab, its name. Both return a string to free with mc_string_free, NULL on failure. */

/* A library's values, from the file's text (NULL: not a library). */
char *mc_rpl_parse(const char *text);

/* A library's file text, from its values. */
char *mc_rpl_serialize(const char *values);

/* REAPER files: effect chains (.RfxChain) and presets. The values cross as JSON in the app's
 * own format (ChainPreset).
 * All return a string to free with mc_string_free, NULL on failure. */

/* An .RfxChain file's text for a chain (ChainPreset JSON). */
char *mc_reaper_chain_to_rfx(const char *chain);

/* A chain from an .RfxChain file's text: {"chain": ChainPreset, "skipped": n}. */
char *mc_reaper_rfx_to_chain(const char *text, const char *name);

/* The built-in EQ as a JSFX, for REAPER's Effects/MasterChain/10-band EQ. */
char *mc_reaper_eq_jsfx(void);

/* The gain staging as a JSFX, for REAPER's Effects/MasterChain/Gain (an effect's input and
 * output gain are this plugin before and after it in a chain file). */
char *mc_reaper_gain_jsfx(void);

/* REAPER's preset file of a JSFX (presets/js-….ini) as JSON:
 * [{"name", "sliders": {index: value}, "data": base64 of the plugin's own data}]. */
char *mc_reaper_presets_read(const char *text);

/* A JSFX preset file's text for presets (that JSON). */
char *mc_reaper_presets_write(const char *presets);

/* The name of a JSFX's preset file in REAPER's presets folder ("loser/3BandEQ" →
 * "js-loser_3BandEQ.ini"; a full path into REAPER's Effects folder works too). */
char *mc_reaper_presets_file_name(const char *path);

/* Remote control: OSC with REAPER's addresses (.ReaperOSC pattern configs), MIDI controls learned
 * onto those addresses, one command set. Commands reach the app as JSON
 * (masterchain_core::control::Command); the app reports its state as JSON
 * (masterchain_core::control::State) for feedback. Tracks are numbered as in the mixer's REAPER
 * export: each mix, then its sources. */
typedef struct McControl McControl;
typedef void (*McCommandCallback)(void *context, const char *command);

/* A remote control with a pattern config (.ReaperOSC text; NULL: MasterChain's default). */
McControl *mc_control_new(const char *config);
void mc_control_free(McControl *control);

/* Listens for OSC on `port`, sends feedback to host:send_port (host NULL/empty: to the last
 * sender). Commands arrive through `callback` on the OSC thread. False if the port can't open. */
bool mc_control_osc_start(McControl *control, uint16_t port, const char *host, uint16_t send_port,
                          McCommandCallback callback, void *context);
void mc_control_osc_stop(McControl *control);

/* The app's state: what changed goes out as OSC; returns the MIDI feedback for learned controls,
 * one message per line as hex bytes ("B0 07 40"). `all`: everything again. */
char *mc_control_feedback(McControl *control, const char *state, bool all);

/* A MIDI message: the command it gives (JSON) or NULL; while learning, {"learned": address}. */
char *mc_control_midi_in(McControl *control, const uint8_t *bytes, size_t length);

/* The next MIDI control moved is learned onto `address` (NULL cancels). */
void mc_control_learn(McControl *control, const char *address);

/* The learned MIDI controls as their file's text (CSON); and set from it. */
char *mc_control_bindings(McControl *control);
void mc_control_set_bindings(McControl *control, const char *text);

/* The learned MIDI controls for showing them: [{"title", "address"}]; one forgotten by its place. */
char *mc_control_learned(McControl *control);
void mc_control_forget(McControl *control, size_t index);

/* What the input mixer does to the mixes (masterchain_core::mixer): `operation` is "sources",
   "captures", "capturedApps", "moving", "ordered", "orderBy", "orderBefore", "followingLinkedGain",
   "linkedGain", "removingMix", "plan", "nestingOrder", "wouldNest", "facts", "sourceFacts", "edit",
   "editSource" or "tables"; `arguments` a JSON object ("mixes", "multichannel" and what the
   operation takes). Mixes and sources come back with their "facts".
   Returns JSON (free with mc_string_free), NULL for an unknown operation or unfitting arguments. */
char *mc_mixer(const char *operation, const char *arguments);

/* A fader drag: the mixes of the last "plan" with new levels, a flat list (per mix: volume dB,
   mute, solo, pan, source count; per source: level dB, pan, mute, solo, strip level count and
   levels, muted strip count and strips), their gains straight to the engine. False if the
   levels don't fit those mixes (push them whole then). */
bool mc_mixer_push_levels(McEngine *engine, const double *levels, size_t count);

/* The same plugin in another format (Audio Unit <-> CLAP). Binary states cross as base64 text;
   the returned strings are freed with mc_string_free (NULL: none). */
bool mc_plugin_is_same(const char *name, const char *vendor, const char *clap_name, const char *clap_vendor, const char *clap_id);
char *mc_plugin_clap_state_from_au(const char *state);
char *mc_plugin_au_state_from_clap(const char *state, uint32_t type, uint32_t subtype, uint32_t manufacturer, const char *name);
/* source, target: JSON lists of {name, min, max, value}; returns a JSON object, target index -> value. */
char *mc_plugin_transfer(const char *source, const char *target);

/* Effect chains readable in files (JSFX sliders and CLAP values as lists with names, plugins'
   states as files in <base>/plugin-states) and back. `value` is JSON (a scene, a chain, anything with
   chains in it); `names` JSON with "jsfxFolders" and the "clap" effects' parameter names, or NULL.
   Returns JSON (free with mc_string_free), or NULL. */
char *mc_chains_to_file(const char *value, const char *base, const char *names);
char *mc_chains_from_file(const char *value, const char *base, const char *names);

/* A CSON (or JSON) file's text as JSON: the app's files are CSON, its values cross as JSON. */
char *mc_cson_to_json(const char *text);

/* A CSON file's text changed to hold the values of a JSON text: comments and layout stay (an
 * original that isn't CSON, or NULL: written anew). */
char *mc_cson_update(const char *original, const char *json);

/* The mixer's tracks in OSC/MIDI order: [{"mix": id, "source": id?}]. */
char *mc_control_tracks(const char *mixer);

/* MasterChain's default OSC pattern config (.ReaperOSC text). */
char *mc_control_default_config(void);

/* A preset library with all of its presets' data (the plugins' own too), as REAPER exports and
 * imports them: as JSON {"name", "presets": [{"name", "sliders": {index: value}, "data": base64}]},
 * and its file text from such presets. */
char *mc_rpl_read_presets(const char *text);
char *mc_rpl_write_presets(const char *name, const char *presets);

/* Presets of Audio Units (kind "au") and CLAP effects ("clap") in REAPER's formats: its
 * presets/<kind>-….ini files and preset libraries (.rpl). Presets cross as JSON
 * [{"name", "state": base64}]; a library as {"name", "presets": [...]}. The file name takes the
 * manufacturer code and name (au) or the plugin ID (clap). */
char *mc_plugin_presets_read(const char *kind, const char *text);
char *mc_plugin_presets_write(const char *kind, const char *presets);
char *mc_plugin_presets_file_name(const char *kind, const char *a, const char *b);
char *mc_plugin_rpl_read(const char *kind, const char *text);
char *mc_plugin_rpl_write(const char *kind, const char *name, const char *presets);

/* Frees a string this library returned. */
void mc_string_free(char *text);

/* Loads and compiles a JSFX. NULL on failure, with the plugin's messages in `error`
 * (`error_size` bytes, NUL-terminated; may be NULL). Free with mc_jsfx_free. */
McJsfx *mc_jsfx_load(const char *path, double sample_rate, size_t block_size, char *error, size_t error_size);

/* The ysfx instance, valid until mc_jsfx_free. */
ysfx_t *mc_jsfx_handle(McJsfx *jsfx);

/* Sets a slider (any thread); takes effect at the next processed block. */
void mc_jsfx_set_slider(McJsfx *jsfx, uint32_t index, double value);

/* Whether a value set with mc_jsfx_set_slider still waits for the next block (any thread). */
bool mc_jsfx_slider_pending(McJsfx *jsfx, uint32_t index);

/* Processes `frames` samples of each channel in place (audio thread). */
void mc_jsfx_process(McJsfx *jsfx, float *left, float *right, size_t frames);

/* Releases the app's handle; chains that still use the effect keep it until replaced. */
void mc_jsfx_free(McJsfx *jsfx);

/* --- CLAP effects (the same host as on Linux). The engine runs them; everything here but
 * mc_clap_set and mc_clap_value is for the main thread (the plugins' main thread on macOS). */

typedef struct McClap McClap;

/* An installed effect; the strings are valid until mc_clap_rescan. */
typedef struct {
    const char *id;
    const char *name;
    const char *vendor;
    /* The .clap bundle. */
    const char *path;
    /* Its CLAP features, comma-separated (e.g. "audio-effect,reverb"). */
    const char *features;
} McClapInfo;

/* How many CLAP effects are installed ($CLAP_PATH, ~/Library/Audio/Plug-Ins/CLAP,
 * /Library/Audio/Plug-Ins/CLAP; looked for once). */
size_t mc_clap_effect_count(void);
/* Effect `index`; false if there is none. */
bool mc_clap_effect(size_t index, McClapInfo *info);
/* Looks for the installed effects again. */
void mc_clap_rescan(void);
/* Folders looked in besides the usual ones (`count` paths; may be NULL); looks again. */
void mc_clap_set_folders(const char *const *paths, size_t count);
/* The folders looked in ($CLAP_PATH, the usual ones, the extra ones). */
size_t mc_clap_search_path_count(void);
/* Search folder `index` into `buffer` (`size` bytes, NUL-terminated); false if there is none. */
bool mc_clap_search_path(size_t index, char *buffer, size_t size);

/* Loads an effect by its ID, with saved parameter values (`count` IDs and values; may be NULL)
 * and/or its whole saved state (may be NULL). NULL on failure, with why in `error`
 * (`error_size` bytes, NUL-terminated; may be NULL). Free with mc_clap_free. */
McClap *mc_clap_load(const char *id, double sample_rate, size_t block_size,
                     const uint32_t *param_ids, const double *param_values, size_t count,
                     const uint8_t *state, size_t state_size, char *error, size_t error_size);

/* A parameter; the strings are valid until mc_clap_free. */
typedef struct {
    uint32_t id;
    const char *name;
    /* Its group (e.g. "Filter/Envelope"), may be empty. */
    const char *module;
    double min;
    double max;
    double default_value;
    bool stepped;
    /* Names of the values of a stepped parameter with few values (mc_clap_param_choice). */
    size_t choice_count;
} McClapParam;

size_t mc_clap_param_count(McClap *clap);
/* Parameter `index`; false if there is none. */
bool mc_clap_param(McClap *clap, size_t index, McClapParam *param);
/* Name of value `choice` of stepped parameter `index` (NULL if none). */
const char *mc_clap_param_choice(McClap *clap, size_t index, size_t choice);
/* A parameter's current value, NaN if there is no such parameter (any thread). */
double mc_clap_value(McClap *clap, uint32_t id);
/* Sets a parameter (any thread); takes effect at the next processed block. */
void mc_clap_set(McClap *clap, uint32_t id, double value);

/* The whole state (CLAP state extension), `*size` bytes; NULL if it has none. Free with
 * mc_clap_state_free. */
uint8_t *mc_clap_save_state(McClap *clap, size_t *size);
void mc_clap_state_free(uint8_t *data, size_t size);
/* Loads a whole saved state into the running effect (a preset); its parameters' values are read
 * back. False if it has no state support or refused it. Main thread. */
bool mc_clap_load_state(McClap *clap, const uint8_t *data, size_t size);

/* Its latency in frames (0 if it reports none). */
uint32_t mc_clap_latency(McClap *clap);

/* Its window (macOS: embedded into an NSView of the app). */
bool mc_clap_gui_supported(McClap *clap);
/* Puts its window into `nsview` and shows it; its size in points to width/height. False if it
 * couldn't (why in `error`, `error_size` bytes; may be NULL). */
bool mc_clap_gui_open(McClap *clap, void *nsview, uint32_t *width, uint32_t *height, char *error, size_t error_size);
void mc_clap_gui_close(McClap *clap);
/* Whether the user may resize it. */
bool mc_clap_gui_can_resize(McClap *clap);
/* Asks it for this size (points); width/height get the size it took. False if it didn't. */
bool mc_clap_gui_set_size(McClap *clap, uint32_t *width, uint32_t *height);
/* The size it asked for since the last call (any thread); false if none. */
bool mc_clap_gui_take_resize_request(McClap *clap, uint32_t *width, uint32_t *height);
/* Whether it closed its window itself since the last call (any thread). */
bool mc_clap_gui_take_closed(McClap *clap);

/* Releases the app's handle; chains that still use the effect keep it until replaced. */
void mc_clap_free(McClap *clap);

#ifdef __cplusplus
}
#endif

#endif
