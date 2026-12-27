"""Bit-exact reference for mdct_core: FDK-AAC's own mdct_block().

Run directly ("make golden") to check the reference itself against the ISO
formula of ../mdct_vec.py before trusting it.
"""
import ctypes
import math
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

LONG, START, SHORT, STOP = 0, 1, 2, 3
SINE, KBD = 0, 1
LEFT, RIGHT = 0, 1


class Golden:
    """Two audio channels, each with its own window history.

    The block sequence of a channel must be a legal one.  FDK does not check
    it and writes outside its buffer when, say, SHORT follows LONG.
    """

    _lib = None

    def __init__(self):
        if Golden._lib is None:
            lib = ctypes.CDLL(os.path.join(HERE, "libfdk_mdct.so"))
            lib.golden_reset.argtypes = [ctypes.c_int]
            lib.golden_reset.restype = None
            lib.golden_mdct.argtypes = [
                ctypes.c_int, ctypes.POINTER(ctypes.c_short), ctypes.c_int,
                ctypes.c_int, ctypes.POINTER(ctypes.c_int)]
            lib.golden_mdct.restype = ctypes.c_int
            Golden._lib = lib
        self.reset()

    def clear(self, ch):
        self._lib.golden_reset(ch)

    def reset(self):
        self.clear(LEFT)
        self.clear(RIGHT)

    def mdct(self, ch, pcm, block, shape, clear=0):
        """Return (exponent, 1024 coefficients as unsigned 32-bit words)."""
        assert len(pcm) == 2048
        if clear:
            self.clear(ch)
        spec = (ctypes.c_int * 1024)()
        exp = self._lib.golden_mdct(ch, (ctypes.c_short * 2048)(*pcm),
                                    block, shape, spec)
        return exp, [v & 0xFFFFFFFF for v in spec]


def self_check():
    from mdct_vec import iso_frame
    rng = random.Random(1)
    golden = Golden()
    history = {}
    worst = float("inf")
    path = (LONG, START, SHORT, SHORT, STOP, LONG)
    for shape in (SINE, KBD):
        for block in path:
            pcm = [rng.randint(-32768, 32767) for _ in range(2048)]
            right = (128 if block in (START, SHORT) else 1024, shape)
            ref = iso_frame(pcm, block, history.get(0, right), right)
            history[0] = right
            exp, spec = golden.mdct(LEFT, pcm, block, shape)
            scale = 2.0 ** (exp - 16)
            out = [(v - (1 << 32) if v >> 31 else v) * scale for v in spec]
            err = sum((a - b) ** 2 for a, b in zip(out, ref))
            snr = 10 * math.log10(sum(b * b for b in ref) / err)
            worst = min(worst, snr)
    print("FDK against the ISO formula: worst SNR %.1f dB" % worst)
    if worst < 80:
        print("FAIL: golden")
        return 1
    print("PASS: golden")
    return 0


if __name__ == "__main__":
    sys.exit(self_check())
