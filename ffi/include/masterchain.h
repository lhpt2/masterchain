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

#ifdef __cplusplus
extern "C" {
#endif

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

void mc_eq_free(McEq *eq);

/* --- Shared engine ------------------------------------------------------------------------
 * Per I/O cycle: routing per output channel (L, R, L+R of the stereo mix, or a device input),
 * each pair's effect chain (the app's, called back), aux outputs (a pair following another
 * gets its signal after the chain), volume (ramped) – the same as on Linux. */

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

/* Runs a pair's effect chain in place on its two channels (audio thread). */
typedef void (*McPairChain)(void *context, size_t pair, float *left, float *right, size_t frames);

/* An engine for `channels` output channels; `chain` (NULL: none) is called for every pair
 * with its own chain. `context` must stay valid until mc_engine_free. */
McEngine *mc_engine_new(size_t channels, McPairChain chain, void *context);

/* Source per output channel as stored (0 off, 1 L, 2 R, 3 L+R, 64 + n: input n). Live. */
void mc_engine_set_routes(McEngine *engine, const uint8_t *routes, size_t count);

/* Per pair: the pair it follows, or -1. Live. */
void mc_engine_set_follows(McEngine *engine, const int16_t *follows, size_t count);

/* Linear gain per output channel; channels without an entry play at 1. Live. */
void mc_engine_set_gains(McEngine *engine, const float *gains, size_t count);

/* One I/O cycle (audio thread). Output channels beyond the engine's are silenced. */
void mc_engine_process(McEngine *engine, McInput left, McInput right,
                       const McInput *device, size_t device_count,
                       const McOutput *outputs, size_t output_count, size_t frames);

void mc_engine_free(McEngine *engine);

#ifdef __cplusplus
}
#endif

#endif
