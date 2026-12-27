#!/usr/bin/env python3
"""Stimulus generator and result checker for tb_mdct_core (Python 3.6+, no numpy).

  python3 mdct_vec.py gen     write stim.txt (read by tb_mdct_core.vhd)
  python3 mdct_vec.py check   compare rtl_out.txt with the MDCT of ISO/IEC 14496-3

stim.txt    per frame: "channel block shape clear label", then 2048 PCM values
rtl_out.txt per frame: "exp cycles", then 1024 coefficients as 8 hex digits

The reference is the ISO formula in floating point,
    X[k] = 2 * sum z[n] * cos(2*pi/N * (n + n0) * (k + 1/2)),
computed directly from the PCM.  It shares no table and no FFT with the RTL.
RTL coefficients are scaled to the same unit by 2**(exp - 16).
"""
import math
import random
import sys

LONG, START, SHORT, STOP = 0, 1, 2, 3
SINE, KBD = 0, 1
BLOCKS = ("LONG", "START", "SHORT", "STOP")
SHAPES = ("SINE", "KBD")

# A frame passes when its SNR reaches SNR_MIN_DB, or when no coefficient is off
# by more than ERR_MAX (quiet input: only rounding noise is left).
SNR_MIN_DB = 80.0
ERR_MAX = 0.5


# ---------------------------------------------------------------- stimulus
def make_frames():
    """Return a list of (channel, block, shape, clear, label, pcm)."""
    rng = random.Random(1)
    frames = []

    def sine(n, freq, amp):
        return int(round(amp * math.sin(2 * math.pi * freq * n / 48000.0)))

    # MDCT-01: one LONG frame, 1 kHz sine.
    pcm = [sine(n, 1000, 29000) for n in range(2048)]
    frames.append((0, LONG, KBD, 1, "MDCT-01", pcm))

    # MDCT-03 and MDCT-04: L and R interleaved.  R switches blocks one frame
    # later than L and uses the other window shape, so any mix-up between the
    # two histories gives a wrong left slope.
    blocks_l = [LONG, START, SHORT, STOP, LONG, LONG, START, SHORT, SHORT, STOP]
    blocks_r = [LONG, LONG, START, SHORT, STOP, LONG, LONG, START, SHORT, STOP]
    total = 1024 * (len(blocks_l) + 1)
    sig_l = [sine(n, 1000, 20000) + rng.randint(-3000, 3000)
             for n in range(total)]
    sig_r = [sine(n, 5300, 12000) + rng.randint(-8000, 8000)
             for n in range(total)]
    for t in range(len(blocks_l)):
        clear = 1 if t == 0 else 0
        shape_l = KBD if t < 5 else SINE
        cut = slice(1024 * t, 1024 * t + 2048)
        frames.append((0, blocks_l[t], shape_l, clear, "MDCT-04", sig_l[cut]))
        frames.append((1, blocks_r[t], 1 - shape_l, clear, "MDCT-04",
                       sig_r[cut]))

    # MDCT-05: extreme input values.
    impulse = [0] * 2048
    impulse[700] = 32767
    noise = [rng.randint(-32768, 32767) for _ in range(2048)]
    for name, pcm in (("zero", [0] * 2048), ("impulse", impulse),
                      ("+32767", [32767] * 2048), ("-32768", [-32768] * 2048),
                      ("noise", noise)):
        for block in (LONG, SHORT):
            frames.append((0, block, KBD, 1, "MDCT-05:" + name, pcm))
    return frames


def generate():
    frames = make_frames()
    with open("stim.txt", "w") as f:
        for ch, block, shape, clear, label, pcm in frames:
            f.write("%d %d %d %d %s\n" % (ch, block, shape, clear, label))
            f.write("\n".join(map(str, pcm)) + "\n")
    print("stim.txt: %d frames" % len(frames))


# ---------------------------------------------------------------- reference
def bessel_i0(x):
    total = term = 1.0
    k = 1
    while term > 1e-18 * total:
        term *= (x / (2 * k)) ** 2
        total += term
        k += 1
    return total


def rising_slope(length, shape):
    if shape == SINE:
        return [math.sin(math.pi * (n + 0.5) / (2 * length))
                for n in range(length)]
    alpha = 4 if length == 1024 else 6
    kernel = [bessel_i0(math.pi * alpha *
                        math.sqrt(1 - (2.0 * n / length - 1) ** 2))
              for n in range(length + 1)]
    total = sum(kernel)
    out, acc = [], 0.0
    for n in range(length):
        acc += kernel[n]
        out.append(math.sqrt(acc / total))
    return out


SLOPES = {(n, s): rising_slope(n, s) for n in (128, 1024) for s in (SINE, KBD)}
COS = {m: [math.cos(math.pi * i / (4 * m)) for i in range(8 * m)]
       for m in (128, 1024)}


def iso_mdct(x, m, left, right):
    """MDCT of 2*m samples; left and right are (slope length, shape)."""
    flat_l, flat_r = (m - left[0]) // 2, (m - right[0]) // 2
    window = ([0.0] * flat_l + SLOPES[left] + [1.0] * flat_l +
              [1.0] * flat_r + SLOPES[right][::-1] + [0.0] * flat_r)
    z = [a * b for a, b in zip(x, window)]
    table, period = COS[m], 8 * m
    out = []
    for k in range(m):
        step = 2 * k + 1
        first = (m + 1) * step
        out.append(2 * sum(v * table[i % period] for v, i in
                           zip(z, range(first, first + 4 * m * step,
                                        2 * step))))
    return out


def iso_frame(pcm, block, left, right):
    if block == SHORT:
        out = []
        for q in range(8):
            base = 448 + 128 * q
            out += iso_mdct(pcm[base:base + 256], 128, left, right)
            left = right
        return out
    return iso_mdct(pcm, 1024, left, right)


# ---------------------------------------------------------------- checker
def read_stim():
    frames = []
    with open("stim.txt") as f:
        for line in f:
            ch, block, shape, clear, label = line.split()
            pcm = [int(next(f)) for _ in range(2048)]
            frames.append((int(ch), int(block), int(shape), int(clear),
                           label, pcm))
    return frames


def check():
    frames = read_stim()
    with open("rtl_out.txt") as f:
        lines = f.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    if len(lines) != 1025 * len(frames):
        print("FAIL: rtl_out.txt has %d lines, expected %d "
              "(simulation did not finish?)" % (len(lines), 1025 * len(frames)))
        return 1

    print("  # test             ch block window  exp cycles  SNR(dB)  max err")
    history = {}
    failed = 0
    for i, (ch, block, shape, clear, label, pcm) in enumerate(frames):
        exp, cycles = map(int, lines[1025 * i].split())
        words = lines[1025 * i + 1:1025 * (i + 1)]

        right = (128 if block in (START, SHORT) else 1024, shape)
        left = right if clear or ch not in history else history[ch]
        history[ch] = right
        ref = iso_frame(pcm, block, left, right)

        try:
            raw = [int(w, 16) for w in words]
        except ValueError:
            print("%3d %-16s FAIL: undefined value (X/U) in the output"
                  % (i, label))
            failed += 1
            continue
        scale = 2.0 ** (exp - 16)
        rtl = [(v - (1 << 32) if v >> 31 else v) * scale for v in raw]
        err = [a - b for a, b in zip(rtl, ref)]
        max_err = max(map(abs, err))
        p_ref = sum(v * v for v in ref)
        p_err = sum(v * v for v in err)
        if p_ref == 0 or p_err == 0:
            snr = float("inf") if p_err == 0 else float("-inf")
        else:
            snr = 10 * math.log10(p_ref / p_err)

        good = (exp == (9 if block == SHORT else 12) and
                (snr >= SNR_MIN_DB or max_err <= ERR_MAX))
        failed += not good
        print("%3d %-16s  %s %-5s %-5s   %3d %6d %8.1f %8.3f  %s" %
              (i, label, "LR"[ch], BLOCKS[block], SHAPES[shape], exp, cycles,
               snr, max_err, "ok" if good else "FAIL"))

    if failed:
        print("FAIL: mdct_core, %d of %d frames" % (failed, len(frames)))
        return 1
    print("PASS: mdct_core, %d frames" % len(frames))
    return 0


if __name__ == "__main__":
    if sys.argv[1:] == ["gen"]:
        generate()
    elif sys.argv[1:] == ["check"]:
        sys.exit(check())
    else:
        sys.exit(__doc__)
