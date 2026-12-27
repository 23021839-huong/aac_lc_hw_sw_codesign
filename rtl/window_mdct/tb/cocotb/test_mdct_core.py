"""cocotb tests of mdct_core.  Test IDs follow the aac_accel test plan.

Every coefficient of every frame must equal FDK's mdct_block() bit for bit
(0 LSB), see fdk_golden.py.  On top of that the tests check the handshake,
the latency, reset, and that activity on the inputs cannot disturb a frame.

Inputs change and outputs are sampled on the falling clock edge, in the middle
of the cycle the rising-edge logic sees, so no result depends on delta cycles.
"""
import glob
import math
import os
import random
import wave

import cocotb
from cocotb.clock import Clock
from cocotb.simtime import get_sim_time
from cocotb.triggers import FallingEdge, RisingEdge, Timer, with_timeout

from fdk_golden import (Golden, KBD, LEFT, LONG, RIGHT, SHORT, SINE, START,
                        STOP)

CLK_NS = 10
MAX_CYCLES = 20000  # a frame takes about 8500
BLOCKS = ("LONG", "START", "SHORT", "STOP")
CHANNELS = ("L", "R")
EXPONENT = {LONG: 12, START: 12, SHORT: 9, STOP: 12}

# Block types that fit together: the right slope of a frame has to have the
# length of the left slope of the next one.
NEXT = {LONG: (LONG, START), START: (SHORT, STOP),
        SHORT: (SHORT, STOP), STOP: (LONG, START)}

SOAK_FRAMES = int(os.getenv("SOAK_FRAMES", "200"))
WAV_FRAMES = int(os.getenv("WAV_FRAMES", "100"))


# --------------------------------------------------------------------- driver
class Core:
    """Drives mdct_core and compares every frame with the FDK reference.

    All methods start and end just after a falling clock edge.
    """

    def __init__(self, dut):
        self.dut = dut
        self.log = dut._log
        self.golden = Golden()
        self.fall = FallingEdge(dut.clk)
        self.expected = None  # spectrum that the read port has to return
        self.latency = {}     # block type -> cycles from start to done
        self.frames = 0

    async def setup(self):
        dut = self.dut
        dut.spec_rd_en.value = 0
        dut.spec_rd_index.value = 0
        Clock(dut.clk, CLK_NS, "ns").start()
        await self.reset()

    def idle_inputs(self):
        dut = self.dut
        dut.pcm_valid.value = 0
        dut.pcm_index.value = 0
        dut.pcm_data.value = 0
        dut.start.value = 0
        dut.block_type.value = LONG
        dut.right_shape.value = SINE
        dut.clear_history.value = 0
        dut.channel.value = LEFT

    async def reset(self):
        """Assert the asynchronous reset now, release it 3 cycles later."""
        dut = self.dut
        dut.rst_n.value = 0
        self.idle_inputs()
        await Timer(1, "ns")
        for name in ("busy", "done", "pcm_ready", "spec_rd_valid"):
            self.expect(name, 0, "during reset")
        for _ in range(3):
            await self.fall
        dut.rst_n.value = 1
        self.golden.reset()
        await self.fall
        self.expect("busy", 0, "after reset")
        self.expect("done", 0, "after reset")
        self.expect("pcm_ready", 1, "after reset")

    def expect(self, name, value, when):
        got = getattr(self.dut, name).value
        assert got == value, f"{name} is {got} {when}, expected {value}"

    async def load(self, pcm, first=0, gap=0.0):
        """Write pcm to indices first, first+1, ...

        gap is the probability of an idle cycle before each sample; in idle
        cycles the index and data inputs carry garbage.
        """
        dut = self.dut
        for i, sample in enumerate(pcm, first):
            while gap and random.random() < gap:
                dut.pcm_valid.value = 0
                dut.pcm_index.value = random.randrange(2048)
                dut.pcm_data.value = random.randrange(1 << 16)
                await self.fall
            dut.pcm_valid.value = 1
            dut.pcm_index.value = i
            dut.pcm_data.value = sample & 0xFFFF
            await self.fall
        dut.pcm_valid.value = 0

    async def transform(self, ch, pcm, block, shape, clear=0, disturb=False):
        """Start the loaded frame and wait until it is done.

        With disturb every input except the read port toggles randomly while
        the core is busy, and the status outputs are checked in every cycle.
        """
        dut = self.dut
        exp, spec = self.golden.mdct(ch, pcm, block, shape, clear)
        name = f"frame {self.frames} {CHANNELS[ch]} {BLOCKS[block]}"
        self.frames += 1

        dut.channel.value = ch
        dut.block_type.value = block
        dut.right_shape.value = shape
        dut.clear_history.value = clear
        dut.start.value = 1
        begin = get_sim_time("ns") + CLK_NS / 2  # the edge that takes start
        await self.fall
        self.idle_inputs()

        if disturb:
            for _ in range(MAX_CYCLES):
                if dut.done.value == 1:
                    break
                self.expect("busy", 1, f"in {name}")
                self.expect("done", 0, f"in {name}")
                self.expect("pcm_ready", 0, f"in {name}")
                dut.start.value = random.getrandbits(1)
                dut.block_type.value = random.randrange(4)
                dut.right_shape.value = random.getrandbits(1)
                dut.clear_history.value = random.getrandbits(1)
                dut.channel.value = random.getrandbits(1)
                dut.pcm_valid.value = random.getrandbits(1)
                dut.pcm_index.value = random.randrange(2048)
                dut.pcm_data.value = random.randrange(1 << 16)
                await self.fall
            else:
                raise AssertionError(f"{name}: no done")
            self.idle_inputs()
            finished = get_sim_time("ns") - CLK_NS / 2
        else:
            self.expect("busy", 1, f"at the start of {name}")
            await with_timeout(RisingEdge(dut.done), MAX_CYCLES * CLK_NS, "ns")
            finished = get_sim_time("ns")
            await self.fall

        self.expect("done", 1, f"at the end of {name}")
        self.expect("busy", 0, f"at the end of {name}")
        got_exp = dut.mdct_exp.value.to_unsigned()
        assert got_exp == exp == EXPONENT[block], \
            f"{name}: mdct_exp {got_exp}, FDK {exp}"

        cycles = round((finished - begin) / CLK_NS)
        assert self.latency.setdefault(block, cycles) == cycles, \
            f"{name}: {cycles} cycles, before {self.latency[block]}"

        await self.fall
        self.expect("done", 0, f"one cycle after the end of {name}")
        self.expect("pcm_ready", 1, f"after {name}")
        self.expected = (name, spec)

    async def read(self, order=None, gap=0.0):
        """Read the spectrum, one coefficient per clock, and compare it."""
        dut = self.dut
        name, spec = self.expected
        wrong = []
        for k in range(1024) if order is None else order:
            while gap and random.random() < gap:
                dut.spec_rd_en.value = 0
                dut.spec_rd_index.value = random.randrange(1024)
                await self.fall
                self.expect("spec_rd_valid", 0, "without a read")
            dut.spec_rd_en.value = 1
            dut.spec_rd_index.value = k
            await self.fall
            self.expect("spec_rd_valid", 1, "one cycle after a read")
            got = str(dut.spec_rd_data.value)  # text, so that U and X show up
            if got != format(spec[k], "032b"):
                wrong.append((k, got))
        dut.spec_rd_en.value = 0
        await self.fall
        self.expect("spec_rd_valid", 0, "after the last read")

        if wrong:
            for k, got in wrong[:8]:
                self.log.error("%s: X[%d] = %s, FDK %s", name, k, got,
                               format(spec[k], "032b"))
            raise AssertionError(
                f"{name}: {len(wrong)} coefficients differ from FDK")

    async def frame(self, ch, pcm, block, shape, clear=0):
        await self.load(pcm)
        await self.transform(ch, pcm, block, shape, clear)
        await self.read()

    def summary(self):
        text = ", ".join(f"{BLOCKS[b]} {c}"
                         for b, c in sorted(self.latency.items()))
        self.log.info("%d frames equal to FDK; cycles: %s", self.frames, text)


# ------------------------------------------------------------------- stimulus
def noise(peak=32768):
    return [random.randint(-peak, peak - 1) for _ in range(2048)]


def sine(freq, amplitude):
    step = 2 * math.pi * freq / 48000
    return [round(amplitude * math.sin(step * n)) for n in range(2048)]


def impulse(position, value=-32768):
    pcm = [0] * 2048
    pcm[position] = value
    return pcm


def largest(block, k):
    """Full-scale signs that add up in coefficient k: the largest output."""
    def signs(m, k):
        return [32767 if math.cos(math.pi / (4 * m) * (2 * n + 1 + m) *
                                  (2 * k + 1)) >= 0 else -32768
                for n in range(2 * m)]
    if block != SHORT:
        return signs(1024, k)
    pcm = [random.choice((-32768, 32767)) for _ in range(2048)]
    base = 448 + 128 * (k // 128)
    pcm[base:base + 256] = signs(128, k % 128)
    return pcm


def random_pcm():
    kind = random.randrange(6)
    if kind == 0:
        return noise()
    if kind == 1:
        return noise(1 << random.randrange(1, 15))
    if kind == 2:
        return sine(random.uniform(20, 23000), random.randint(1, 32767))
    if kind == 3:
        return [random.choice((-32768, 32767)) for _ in range(2048)]
    if kind == 4:
        return impulse(random.randrange(2048), random.randint(-32768, 32767))
    quiet = random.randrange(2048)  # silence, then an attack
    return [0] * quiet + noise()[quiet:]


def random_path(length):
    path = [random.choice((LONG, START, SHORT, STOP))]
    while len(path) < length:
        path.append(random.choice(NEXT[path[-1]]))
    return path


def all_transitions():
    """Closed walk over every legal (block, shape) -> (block, shape) step.

    There are 8 nodes with 4 steps each; every node is also entered 4 times,
    so an Eulerian circuit visits each of the 32 steps exactly once.
    """
    todo = {}
    for block in NEXT:
        for shape in (SINE, KBD):
            steps = [(b, s) for b in NEXT[block] for s in (SINE, KBD)]
            random.shuffle(steps)
            todo[block, shape] = steps
    stack, walk = [random.choice(list(todo))], []
    while stack:
        if todo[stack[-1]]:
            stack.append(todo[stack[-1]].pop())
        else:
            walk.append(stack.pop())
    walk.reverse()
    assert len(walk) == 33
    return walk


# ---------------------------------------------------------------------- tests
@cocotb.test()
async def mdct_01_single_long_frame(dut):
    """One LONG frame, 1 kHz sine."""
    core = Core(dut)
    await core.setup()
    await core.frame(LEFT, sine(1000, 29000), LONG, KBD)
    core.summary()


@cocotb.test()
async def mdct_03_every_transition(dut):
    """Every legal block and window-shape transition, in both channels."""
    core = Core(dut)
    await core.setup()
    walks = (all_transitions(), all_transitions())
    covered = set()
    for t in range(33):
        for ch in (LEFT, RIGHT):
            block, shape = walks[ch][t]
            await core.frame(ch, noise(), block, shape)
            if t:
                covered.add((ch, walks[ch][t - 1], walks[ch][t]))
    dut._log.info("transition coverage: %d of 64", len(covered))
    assert len(covered) == 64
    core.summary()


@cocotb.test()
async def mdct_04_channels_do_not_mix(dut):
    """L and R in random order, with unrelated blocks, shapes and content."""
    core = Core(dut)
    await core.setup()
    # Count the frames that a core with one history for both channels would get
    # wrong.  Without such frames the test would prove nothing.
    history, latest, exposed = {}, None, 0
    paths = [random_path(30), random_path(30)]
    order = [LEFT] * 30 + [RIGHT] * 30
    random.shuffle(order)
    for ch in order:
        block, shape = paths[ch].pop(0), random.getrandbits(1)
        await core.frame(ch, noise(), block, shape)
        exposed += ch in history and history[ch] != latest
        latest = history[ch] = (block in (START, SHORT), shape)
    dut._log.info("%d of 60 frames would expose a shared history", exposed)
    assert exposed >= 5
    core.summary()


@cocotb.test()
async def mdct_05_extreme_input(dut):
    """Silence, full scale, 1 LSB, largest possible outputs, impulses."""
    core = Core(dut)
    await core.setup()
    signals = [
        lambda b: [0] * 2048,
        lambda b: [32767] * 2048,
        lambda b: [-32768] * 2048,
        lambda b: [32767, -32768] * 1024,
        lambda b: [random.choice((-32768, 32767)) for _ in range(2048)],
        lambda b: [random.choice((-1, 0, 1)) for _ in range(2048)],
    ]
    for k in (0, 1, 127, 128, 511, 512, 1022, 1023, random.randrange(1024)):
        signals.append(lambda b, k=k: largest(b, k))
    for make in signals:
        shape = random.getrandbits(1)
        for block in (LONG, START, SHORT, STOP):
            await core.frame(LEFT, make(block), block, shape)
    # Both sides of every border between flat and sloped window parts.
    for position in (0, 447, 448, 575, 576, 1023, 1024, 1471, 1472, 1599,
                     1600, 2047):
        for block in (LONG, START, SHORT, STOP):
            await core.frame(RIGHT, impulse(position), block, KBD)
    core.summary()


@cocotb.test()
async def mdct_06a_gaps_and_random_reads(dut):
    """Interrupted PCM loading; spectrum read in random order with gaps."""
    core = Core(dut)
    await core.setup()
    for block, gap in ((LONG, 0.1), (START, 0.5), (SHORT, 0.9), (STOP, 0.3)):
        pcm = noise()
        await core.load(pcm, gap=gap)
        await core.transform(LEFT, pcm, block, SINE)
        await core.read(random.sample(range(1024), 1024), gap=gap)
        await core.read()  # reading does not change the spectrum
    core.summary()


@cocotb.test()
async def mdct_06b_inputs_toggle_while_busy(dut):
    """start, block type, clear_history, PCM... are ignored during a frame."""
    core = Core(dut)
    await core.setup()
    for block in (LONG, START, SHORT, STOP):
        for ch in (LEFT, RIGHT):
            pcm = noise()
            await core.load(pcm)
            await core.transform(ch, pcm, block, KBD, disturb=True)
            await core.read()
    core.summary()


@cocotb.test()
async def mdct_06c_reset_at_any_time(dut):
    """Reset while loading and in every processing step, then a new frame."""
    core = Core(dut)
    await core.setup()
    # Cycle after start, one or more per step of a LONG frame:
    # fold, pre-rotation, FFT, copy to post, post-rotation, last cycles.
    for cycle in (None, 1, 500, 1026, 1800, 2700, 4000, 5100, 6000, 8400,
                  8503, random.randrange(1, 8500)):
        # Leaves a 128-sample slope in both histories; reset has to erase it.
        for ch in (LEFT, RIGHT):
            await core.frame(ch, noise(), START, KBD)
        if cycle is None:
            await core.load(noise()[:777])
        else:
            await core.load(noise())
            dut.block_type.value = LONG
            dut.start.value = 1
            await core.fall
            core.idle_inputs()
            for _ in range(cycle - 1):
                await core.fall
            core.expect("busy", 1, f"{cycle} cycles after start")
        # Not aligned with the clock: the reset is asynchronous.
        await Timer(random.choice((1, 2, 3, 7, 8)), "ns")
        await core.reset()
        for ch in (LEFT, RIGHT):
            await core.frame(ch, noise(), random.choice((LONG, STOP)), SINE)
    core.summary()


@cocotb.test()
async def mdct_06d_clear_history(dut):
    """clear_history forgets the selected channel and only that one."""
    core = Core(dut)
    await core.setup()

    async def leave_short_slope():
        for ch in (LEFT, RIGHT):
            await core.frame(ch, noise(), START, KBD)

    for cleared in (LEFT, RIGHT):
        # Together with start.
        await leave_short_slope()
        await core.frame(cleared, noise(), STOP, SINE, clear=1)
        await core.frame(1 - cleared, noise(), STOP, SINE)

        # On its own, in the middle of loading a frame of the other channel.
        await leave_short_slope()
        pcm = noise()
        await core.load(pcm[:1000])
        dut.channel.value = cleared
        dut.clear_history.value = 1
        await core.fall
        dut.clear_history.value = 0
        core.golden.clear(cleared)
        await core.load(pcm[1000:], first=1000)
        await core.transform(1 - cleared, pcm, STOP, SINE)
        await core.read()
        await core.frame(cleared, noise(), STOP, SINE)
    core.summary()


@cocotb.test()
async def mdct_06e_read_while_loading(dut):
    """The spectrum stays readable while the next frame is loaded."""
    core = Core(dut)
    await core.setup()
    pcm = noise()
    await core.load(pcm)
    for block in (LONG, START, SHORT, STOP, LONG):
        await core.transform(RIGHT, pcm, block, KBD)
        reader = cocotb.start_soon(core.read())
        pcm = noise()
        await core.load(pcm)
        await reader
        await core.read()  # still the old frame, new PCM is not started yet
    core.summary()


def read_wav(path):
    with wave.open(path, "rb") as f:
        assert f.getsampwidth() == 2, f"{path}: not 16-bit"
        channels = f.getnchannels()
        data = memoryview(f.readframes(f.getnframes())).cast("h")
    return data[0::channels].tolist(), data[channels - 1::channels].tolist()


@cocotb.test()
async def mdct_07_real_audio(dut):
    """WAV_FRAMES stereo frames, spread over all files of WAV_DIR."""
    folder = os.environ.get("WAV_DIR", "")
    files = sorted(glob.glob(os.path.join(folder, "*.wav")))
    assert files, f"no .wav file in WAV_DIR={folder}"
    core = Core(dut)
    await core.setup()
    left = WAV_FRAMES
    for i, path in enumerate(files):
        count = -(-left // (len(files) - i))
        left -= count
        if count == 0:
            continue
        signal = read_wav(path)
        span = len(signal[0]) - 1024 * (count + 1)
        assert span >= 0, f"{path} is too short"
        begin = random.randrange(span + 1)
        for t, block in enumerate(random_path(count)):
            shape = random.getrandbits(1)
            first = begin + 1024 * t
            for ch in (LEFT, RIGHT):
                await core.frame(ch, signal[ch][first:first + 2048], block,
                                 shape, clear=int(t == 0))
        dut._log.info("%s: %d stereo frames", os.path.basename(path), count)
    core.summary()


@cocotb.test()
async def mdct_08_random_soak(dut):
    """SOAK_FRAMES frames with everything random at the same time."""
    core = Core(dut)
    await core.setup()
    previous = [None, None]
    for _ in range(SOAK_FRAMES):
        ch = random.getrandbits(1)
        clear = int(random.random() < 0.1)
        if previous[ch] is None or clear:
            block = random.randrange(4)
        else:
            block = random.choice(NEXT[previous[ch]])
        previous[ch] = block
        pcm = random_pcm()
        await core.load(pcm, gap=random.choice((0, 0, 0.2)))
        await core.transform(ch, pcm, block, random.getrandbits(1), clear,
                             disturb=random.random() < 0.1)
        await core.read(random.sample(range(1024), 1024),
                        gap=random.choice((0, 0, 0.2)))
    core.summary()
