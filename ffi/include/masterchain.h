/*
 * MasterChain's Rust foundation (crate masterchain-ffi) for the macOS app.
 *
 * Functions marked "audio thread" are real-time safe: no allocation, no blocking.
 * No function panics across this boundary.
 */
#ifndef MASTERCHAIN_H
#define MASTERCHAIN_H

#include <stddef.h>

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

#ifdef __cplusplus
}
#endif

#endif
