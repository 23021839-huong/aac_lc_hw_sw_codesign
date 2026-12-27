// Thin C interface to the MDCT of the FDK-AAC encoder, called from Python.
//
// No arithmetic is done here.  The block parameters are the ones used by
// FDKaacEnc_Transform_Real() (cpp/libAACenc/src/transform.cpp), and all the
// computation is FDK's own mdct_block().
#include "mdct.h"
#include "FDK_tools_rom.h"

enum { NUM_CHANNELS = 2, FRAME = 1024 };

static mdct_t state[NUM_CHANNELS]; // window history of each audio channel
static FIXP_DBL spectrum[FRAME] __attribute__((aligned(16)));

// Forget the window history of one channel (cold start).
extern "C" void golden_reset(int ch) { mdct_init(&state[ch], NULL, 0); }

// pcm: 2048 samples, spec: 1024 coefficients, block: BLOCK_TYPE of mdct.h,
// shape: 0 sine, 1 KBD.  Returns the exponent, or -1 when the eight short
// blocks do not share one exponent.
extern "C" int golden_mdct(int ch, const short *pcm, int block, int shape,
                           int *spec) {
  const int is_short = (block == BLOCK_SHORT);
  const int num_spec = is_short ? 8 : 1;
  const int length = is_short ? FRAME / 8 : FRAME;
  const int slope = (is_short || block == BLOCK_START) ? FRAME / 8 : FRAME;
  SHORT exponent[8];

  mdct_block(&state[ch], pcm, FRAME, spectrum, num_spec, length,
             FDKgetWindowSlope(slope, shape), slope, exponent);

  for (int i = 0; i < FRAME; i++) spec[i] = (int)spectrum[i];
  for (int i = 1; i < num_spec; i++)
    if (exponent[i] != exponent[0]) return -1;
  return exponent[0];
}
