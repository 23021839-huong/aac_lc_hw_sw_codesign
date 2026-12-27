"""Kiểm thử IP aac_accel (bản chỉ có MDCT) bằng cocotb.

Python đóng vai hai phía bên ngoài IP:

    phần mềm trên PS   ghi, đọc thanh ghi qua AXI4-Lite     lớp Registers
    AXI DMA            gửi PCM, nhận phổ qua AXI4-Stream    lớp Streams

Lớp Accel ghép hai phần đó lại để chạy trọn một frame stereo, rồi so từng bit
với mdct_block() của FDK (0 LSB), giống bộ kiểm thử của mdct_core.

Ngoài kết quả, mọi bài đều kiểm tra luật của AXI: khi VALID đã lên 1 mà bên kia
chưa READY thì VALID phải giữ nguyên và dữ liệu không được đổi.

Mã bài (IP-01, IP-04, ...) lấy theo kế hoạch kiểm thử aac_accel.

THỜI ĐIỂM ĐỌC, GHI TÍN HIỆU trong một chu kỳ 10 ns:

    cạnh lên     IP cập nhật thanh ghi
    cạnh xuống   Python đổi đầu vào
    4 ns sau     Python đọc đầu ra, 1 ns trước cạnh lên kế tiếp

Đọc sát trước cạnh lên nên giá trị đọc được chính là giá trị IP dùng ở cạnh đó.
"""
import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.simtime import get_sim_time
from cocotb.triggers import FallingEdge, RisingEdge, Timer, with_timeout

from fdk_golden import KBD, LONG, SHORT, SINE, START, STOP, Golden
from test_mdct_core import (BLOCKS, EXPONENT, NEXT, all_transitions, noise,
                            random_path, random_pcm, sine)

CLK_NS = 10
FRAME_TIMEOUT = 200_000  # chu kỳ; một frame stereo cần khoảng 29 400

# Địa chỉ thanh ghi.
CTRL, STATUS, WIN, MDCT_EXP, IRQ_EN = 0x000, 0x004, 0x008, 0x014, 0x018
RESERVED = (0x00C, 0x010, 0x01C, 0x020, 0x100, 0x1FC, 0xFFC)

# Các bit của CTRL.
GO, CLEAR, SOFT_RESET = 1, 2, 4

# Các bit của STATUS.
BUSY, DONE, ERR_SHORT, ERR_LONG, ERR_START = 1, 2, 4, 8, 16

# Số frame của bài IP-07, đổi được khi gọi make.
IP_FRAMES = int(os.getenv("IP_FRAMES", "100"))


def win(left, right):
    """Giá trị thanh ghi WIN từ hai cặp (kiểu khối, dạng cửa sổ)."""
    return left[0] | left[1] << 2 | right[0] << 8 | right[1] << 10


def chance(probability):
    return random.random() < probability


# ---------------------------------------------------------- AXI4-Lite (vai PS)
class Registers:
    """AXI4-Lite master. Mỗi hàm bắt đầu và kết thúc ngay sau cạnh xuống."""

    def __init__(self, dut):
        self.dut = dut
        self.fall = FallingEdge(dut.aclk)
        self.idle()

    def idle(self):
        dut = self.dut
        dut.s_axi_awvalid.value = 0
        dut.s_axi_wvalid.value = 0
        dut.s_axi_arvalid.value = 0
        dut.s_axi_bready.value = 0
        dut.s_axi_rready.value = 0
        for name in ("awaddr", "awprot", "wdata", "wstrb", "araddr", "arprot"):
            getattr(dut, "s_axi_" + name).value = 0

    async def _send(self, channel, delay, **payload):
        """Gửi một lượt trên kênh aw, w hoặc ar sau `delay` chu kỳ."""
        dut = self.dut
        valid = getattr(dut, f"s_axi_{channel}valid")
        ready = getattr(dut, f"s_axi_{channel}ready")
        for _ in range(delay):
            await self.fall
        for name, value in payload.items():
            getattr(dut, "s_axi_" + name).value = value
        valid.value = 1
        for _ in range(100):
            await Timer(4, "ns")
            accepted = ready.value == 1
            await self.fall
            if accepted:
                break
        else:
            raise AssertionError(f"s_axi_{channel}ready không lên 1")
        # Sau khi nhận xong, dữ liệu trên bus không còn ý nghĩa: đổi thành số
        # ngẫu nhiên để lộ lỗi nếu IP còn dùng tới.
        valid.value = 0
        for name in payload:
            signal = getattr(dut, "s_axi_" + name)
            signal.value = random.getrandbits(len(signal))

    async def _receive(self, channel, delay, *names):
        """Nhận một lượt trên kênh b hoặc r, để READY = 0 trong `delay` chu kỳ."""
        dut = self.dut
        valid = getattr(dut, f"s_axi_{channel}valid")
        ready = getattr(dut, f"s_axi_{channel}ready")
        held = None  # nội dung đang bị giữ lại
        for cycle in range(100 + delay):
            ready.value = int(cycle >= delay)
            await Timer(4, "ns")
            now = None
            if valid.value == 1:
                now = [str(getattr(dut, "s_axi_" + name).value)
                       for name in names]
            assert held is None or now == held, \
                f"kênh {channel}: đổi từ {held} sang {now} khi READY = 0"
            held = now
            await self.fall
            if now is not None and cycle >= delay:
                ready.value = 0
                return [int(text, 2) for text in now]
        raise AssertionError(f"s_axi_{channel}valid không lên 1")

    async def write(self, address, data, strobe=0b1111, aw=0, w=0, b=0):
        """Ghi một thanh ghi. aw, w, b: số chu kỳ trễ của từng kênh."""
        send_address = cocotb.start_soon(self._send(
            "aw", aw, awaddr=address, awprot=random.getrandbits(3)))
        send_data = cocotb.start_soon(self._send(
            "w", w, wdata=data, wstrb=strobe))
        await send_address
        await send_data
        response, = await self._receive("b", b, "bresp")
        assert response == 0, f"ghi 0x{address:03X}: BRESP = {response}"

    async def read(self, address, ar=0, r=0):
        await self._send("ar", ar, araddr=address, arprot=random.getrandbits(3))
        data, response = await self._receive("r", r, "rdata", "rresp")
        assert response == 0, f"đọc 0x{address:03X}: RRESP = {response}"
        return data


# ------------------------------------------------------- AXI4-Stream (vai DMA)
class Streams:
    """Phía DMA của hai cổng AXI4-Stream."""

    def __init__(self, dut):
        self.dut = dut
        self.fall = FallingEdge(dut.aclk)
        self.idle()

    def idle(self):
        dut = self.dut
        dut.s_axis_tvalid.value = 0
        dut.s_axis_tlast.value = 0
        dut.s_axis_tdata.value = 0
        dut.m_axis_tready.value = 0

    async def send(self, samples, gap=0.0, last=True):
        """MM2S: gửi các mẫu, TLAST ở mẫu cuối.

        gap: xác suất nghỉ một chu kỳ trước mỗi mẫu. last=False: gói bị đứt
        giữa chừng, không có TLAST.
        """
        dut = self.dut
        for i, sample in enumerate(samples):
            while gap and chance(gap):
                # Khi TVALID = 0, IP không được để ý tới dữ liệu và TLAST.
                dut.s_axis_tvalid.value = 0
                dut.s_axis_tdata.value = random.getrandbits(16)
                dut.s_axis_tlast.value = random.getrandbits(1)
                await self.fall
            dut.s_axis_tvalid.value = 1
            dut.s_axis_tdata.value = sample & 0xFFFF
            dut.s_axis_tlast.value = int(last and i == len(samples) - 1)
            while True:
                await Timer(4, "ns")
                accepted = dut.s_axis_tready.value == 1
                if not accepted:
                    # IP đang tính, chờ tới khi nó nhận tiếp.
                    await RisingEdge(dut.s_axis_tready)
                await self.fall
                if accepted:
                    break
        dut.s_axis_tvalid.value = 0
        dut.s_axis_tlast.value = 0

    async def receive(self, stall=0.0):
        """S2MM: nhận một gói tới TLAST, trả về danh sách chuỗi 32 bit.

        stall: xác suất TREADY = 0 trong mỗi chu kỳ.
        """
        dut = self.dut
        packet = []
        held = None  # beat đang chờ mà chưa được nhận
        while True:
            if held is None and dut.m_axis_tvalid.value != 1:
                # Chưa có gì để nhận. TREADY được phép lên trước TVALID.
                dut.m_axis_tready.value = int(not chance(stall))
                await RisingEdge(dut.m_axis_tvalid)
                await self.fall
            ready = not chance(stall)
            dut.m_axis_tready.value = int(ready)
            await Timer(4, "ns")
            beat = None
            if dut.m_axis_tvalid.value == 1:
                beat = (str(dut.m_axis_tdata.value),
                        str(dut.m_axis_tlast.value))
            assert held is None or beat == held, \
                f"m_axis beat {len(packet)}: đổi từ {held} sang {beat} " \
                "khi TREADY = 0"
            await self.fall
            held = None if ready else beat
            if not ready or beat is None:
                continue
            assert dut.m_axis_tkeep.value == 0b1111
            packet.append(beat[0])
            if beat[1] == "1":
                dut.m_axis_tready.value = 0
                return packet
            assert len(packet) < 2048, "m_axis: hết 2048 beat mà không có TLAST"


# ------------------------------------------------------------- một frame stereo
class Accel:
    def __init__(self, dut):
        self.dut = dut
        self.log = dut._log
        self.regs = Registers(dut)
        self.dma = Streams(dut)
        self.golden = Golden()
        self.fall = FallingEdge(dut.aclk)
        self.frames = 0

    async def setup(self):
        Clock(self.dut.aclk, CLK_NS, "ns").start()
        self.dut.aresetn.value = 0
        await self.fall
        await self.reset()

    async def reset(self):
        """Reset bằng chân aresetn, bắt đầu ngay sau một cạnh xuống."""
        dut = self.dut
        dut.aresetn.value = 0
        self.regs.idle()
        self.dma.idle()
        for _ in range(random.randint(2, 6)):
            await self.fall
            for name in ("s_axi_bvalid", "s_axi_rvalid", "m_axis_tvalid",
                         "s_axis_tready", "irq"):
                value = getattr(dut, name).value
                assert value == 0, f"{name} = {value} trong lúc reset"
        dut.aresetn.value = 1
        self.golden.reset()
        await self.fall

    async def soft_reset(self):
        """Ghi SOFT_RESET, đồng thời DMA cũng dừng."""
        self.dma.idle()
        await self.regs.write(CTRL, SOFT_RESET)
        self.golden.reset()

    async def expect(self, address, value, when):
        got = await self.regs.read(address)
        assert got == value, \
            f"thanh ghi 0x{address:03X} = 0x{got:X} {when}, cần 0x{value:X}"

    def compare(self, name, packet, spectra):
        """So gói nhận được với phổ của FDK: L trước, R sau."""
        expected = [format(x, "032b") for spec in spectra for x in spec]
        assert len(packet) == len(expected) == 2048, \
            f"{name}: gói phổ có {len(packet)} beat, cần 2048"
        wrong = [i for i in range(2048) if packet[i] != expected[i]]
        for i in wrong[:8]:
            self.log.error("%s: %s X[%d] = %s, FDK %s", name, "LR"[i // 1024],
                           i % 1024, packet[i], expected[i])
        assert not wrong, f"{name}: {len(wrong)} hệ số khác FDK"

    async def frame(self, left, right, pcm=None, clear=0, gap=0.0, stall=0.0,
                    use_irq=False, dma_first=None, samples=None, errors=0,
                    during=None):
        """Chạy trọn một frame và kiểm tra mọi kết quả.

        left, right   (kiểu khối, dạng cửa sổ) của hai kênh
        pcm           (2048 mẫu L, 2048 mẫu R), mặc định là nhiễu
        clear         1: xóa lịch sử cửa sổ, ghi cùng START
        gap, stall    xem Streams
        use_irq       chờ ngắt; nếu không thì đọc STATUS liên tục
        dma_first     bật DMA trước hay sau START, mặc định là ngẫu nhiên
        samples       gói PCM thật sự gửi đi, khi muốn gửi sai độ dài
        errors        các cờ lỗi phải có ở cuối frame
        during        hàm chạy song song khi IP đang bận
        """
        dut, regs = self.dut, self.regs
        pcm = pcm or (noise(), noise())
        if samples is None:
            samples = pcm[0] + pcm[1]
        name = (f"frame {self.frames} L={BLOCKS[left[0]]} "
                f"R={BLOCKS[right[0]]}")
        self.frames += 1

        exp_l, spec_l = self.golden.mdct(0, pcm[0], *left, clear=clear)
        exp_r, spec_r = self.golden.mdct(1, pcm[1], *right, clear=clear)
        assert (exp_l, exp_r) == (EXPONENT[left[0]], EXPONENT[right[0]])

        await regs.write(WIN, win(left, right))
        await regs.write(IRQ_EN, int(use_irq))
        if dma_first is None:
            dma_first = chance(0.5)

        def start_dma():
            return (cocotb.start_soon(self.dma.receive(stall)),
                    cocotb.start_soon(self.dma.send(samples, gap)))

        if dma_first:
            receiver, sender = start_dma()
        await regs.write(CTRL, GO | (CLEAR if clear else 0))
        began = get_sim_time("ns")
        if not dma_first:
            receiver, sender = start_dma()
        helper = cocotb.start_soon(during()) if during else None

        timeout = FRAME_TIMEOUT * CLK_NS
        packet = await with_timeout(receiver, timeout, "ns")
        cycles = round((get_sim_time("ns") - began) / CLK_NS)
        await with_timeout(sender, timeout, "ns")
        if helper:
            await with_timeout(helper, timeout, "ns")
        self.compare(name, packet, (spec_l, spec_r))

        # Chờ báo xong theo một trong hai cách phần mềm sẽ dùng.
        if use_irq:
            for _ in range(5):
                if dut.irq.value == 1:
                    break
                await self.fall
            assert dut.irq.value == 1, f"{name}: không có ngắt"
        await self.expect(STATUS, DONE | errors, f"sau {name}")
        await self.expect(MDCT_EXP, exp_l | exp_r << 8, f"sau {name}")

        await regs.write(STATUS, DONE | errors)
        await self.expect(STATUS, 0, f"sau khi xóa cờ của {name}")
        assert dut.irq.value == 0, f"{name}: irq còn 1 sau khi xóa cờ"
        assert dut.m_axis_tvalid.value == 0, f"{name}: thừa beat trên m_axis"
        return cycles


# ------------------------------------------------------------------- các bài
@cocotb.test()
async def ip_01_registers(dut):
    """Giá trị reset, ghi rồi đọc lại, WSTRB, địa chỉ để dành, trễ các kênh."""
    ip = Accel(dut)
    await ip.setup()
    regs = ip.regs

    def delays():
        return {name: random.choice((0, 0, 1, 2, 5)) for name in ("aw", "w", "b")}

    for address in (CTRL, STATUS, WIN, MDCT_EXP, IRQ_EN) + RESERVED:
        await ip.expect(address, 0, "sau reset")

    # So với một bản sao của WIN và IRQ_EN giữ trong Python.
    mask = {WIN: 0x707, IRQ_EN: 0x3}
    copy = {WIN: 0, IRQ_EN: 0}
    addresses = list(mask) + [STATUS, MDCT_EXP] + list(RESERVED)
    for _ in range(300):
        address = random.choice(addresses)
        data, strobe = random.getrandbits(32), random.getrandbits(4)
        await regs.write(address, data, strobe, **delays())
        if address in mask:
            keep = sum(0xFF << 8 * i for i in range(4) if not strobe >> i & 1)
            copy[address] = (copy[address] & keep | data & ~keep) & mask[address]
        address = random.choice(addresses)
        got = await regs.read(address, ar=random.choice((0, 1, 3)),
                              r=random.choice((0, 0, 1, 4)))
        assert got == copy.get(address, 0), \
            f"thanh ghi 0x{address:03X} = 0x{got:X}, " \
            f"cần 0x{copy.get(address, 0):X}"

    # WSTRB(0) = 0 thì không byte nào của CTRL được ghi: IP không chạy.
    await regs.write(CTRL, GO | CLEAR | SOFT_RESET, 0b1110)
    await ip.expect(STATUS, 0, "sau khi ghi CTRL với WSTRB = 1110")
    await ip.expect(CTRL, 0, "vì CTRL luôn đọc ra 0")

    # Đọc và ghi cùng lúc không ảnh hưởng nhau.
    await regs.write(WIN, 0x505)
    for _ in range(20):
        value = random.getrandbits(2)
        writer = cocotb.start_soon(regs.write(IRQ_EN, value, **delays()))
        await ip.expect(WIN, 0x505, "khi đang ghi IRQ_EN")
        await writer
        await ip.expect(IRQ_EN, value, "sau khi ghi")


@cocotb.test()
async def ip_02_one_stereo_frame(dut):
    """Một frame LONG, L và R là hai sóng sin khác nhau, không ngắt quãng."""
    ip = Accel(dut)
    await ip.setup()
    cycles = await ip.frame((LONG, SINE), (LONG, SINE), dma_first=False,
                            pcm=(sine(1000, 29000), sine(3000, 12000)))
    dut._log.info("một frame stereo: %d chu kỳ, %.3f ms ở 100 MHz",
                  cycles, cycles / 1e5)


@cocotb.test()
async def ip_04_random_stalls(dut):
    """TVALID và TREADY ngắt quãng ngẫu nhiên, kết quả không đổi."""
    ip = Accel(dut)
    await ip.setup()
    settings = ((0.0, 0.5), (0.5, 0.0), (0.3, 0.3), (0.05, 0.9), (0.8, 0.1))
    paths = random_path(len(settings)), random_path(len(settings))
    for (gap, stall), left, right in zip(settings, *paths):
        await ip.frame((left, random.getrandbits(1)),
                       (right, random.getrandbits(1)), gap=gap, stall=stall)


@cocotb.test()
async def ip_05_wrong_packet_length(dut):
    """Gói PCM thiếu, thừa: có cờ lỗi, không treo, frame sau vẫn đúng."""
    ip = Accel(dut)
    await ip.setup()
    lengths = [1, 2047, 2048, 2049, 4095, 4097, 6000, 8192,
               random.randrange(2, 4095)]
    random.shuffle(lengths)
    paths = random_path(2 * len(lengths)), random_path(2 * len(lengths))
    windows = [((left, random.getrandbits(1)), (right, random.getrandbits(1)))
               for left, right in zip(*paths)]
    for i, length in enumerate(lengths):
        sent = [random.randint(-32768, 32767) for _ in range(length)]
        # Phần thiếu được tính là 0, phần thừa bị bỏ.
        used = (sent + [0] * 4096)[:4096]
        error = ERR_SHORT if length < 4096 else ERR_LONG
        await ip.frame(*windows[2 * i], pcm=(used[:2048], used[2048:]),
                       samples=sent, errors=error, stall=0.1)
        await ip.frame(*windows[2 * i + 1])  # frame bình thường, không có lỗi


@cocotb.test()
async def ip_06a_writes_while_busy(dut):
    """START và ghi WIN khi đang bận không ảnh hưởng tới frame đang chạy."""
    ip = Accel(dut)
    await ip.setup()
    regs = ip.regs

    async def disturb():
        # Vài thời điểm rải khắp frame. Cờ lỗi phải bật rồi xóa được.
        for _ in range(6):
            for _ in range(random.randrange(200, 4000)):
                await ip.fall
            await regs.write(WIN, random.getrandbits(32))
            await ip.expect(STATUS, BUSY, "giữa frame")
            await regs.write(CTRL, GO | random.choice((0, CLEAR)))
            await ip.expect(STATUS, BUSY | ERR_START, "sau START thừa")
            await regs.write(STATUS, ERR_START)
            await ip.expect(STATUS, BUSY, "sau khi xóa ERR_START")
        await regs.write(CTRL, GO)  # cờ này ở lại tới cuối frame

    # Lịch sử khác nhau ở mỗi frame, nên nếu CLEAR kèm START thừa có tác dụng
    # thì frame sau sẽ sai.
    for left, right in zip(random_path(4), random_path(4)):
        await ip.frame((left, random.getrandbits(1)),
                       (right, random.getrandbits(1)), during=disturb,
                       errors=ERR_START)


@cocotb.test()
async def ip_06b_reset_at_any_time(dut):
    """aresetn và SOFT_RESET ở mọi bước của frame, kể cả khi IP đang chờ DMA."""
    ip = Accel(dut)
    await ip.setup()
    total = await ip.frame((LONG, SINE), (LONG, SINE), dma_first=False)

    # Tỉ lệ trên độ dài frame: nhận L, tính L (3 điểm), gửi L, nhận R, tính R,
    # gửi R.
    for part in (0.01, 0.1, 0.25, 0.4, 0.485, 0.53, 0.75, 0.985):
        for soft in (False, True):
            # Để lại lịch sử SHORT, KBD ở cả hai kênh. Reset phải xóa nó.
            await ip.frame((START, KBD), (START, KBD), clear=1)

            await ip.regs.write(WIN, 0x101)
            await ip.regs.write(IRQ_EN, 1)
            await ip.regs.write(CTRL, GO)
            tasks = [cocotb.start_soon(ip.dma.send(noise() + noise())),
                     cocotb.start_soon(ip.dma.receive(0.05))]
            for _ in range(round(total * part)):
                await ip.fall
            await ip.expect(STATUS, BUSY, f"ở {part:.0%} của frame")
            for task in tasks:
                task.cancel()
            await ip.fall
            if soft:
                await ip.soft_reset()
                await ip.expect(WIN, 0x101, "sau SOFT_RESET, WIN được giữ")
                await ip.expect(IRQ_EN, 1, "sau SOFT_RESET, IRQ_EN được giữ")
            else:
                await ip.reset()
                await ip.expect(WIN, 0, "sau aresetn")
                await ip.expect(IRQ_EN, 0, "sau aresetn")
            await ip.expect(STATUS, 0, "sau reset")
            await ip.expect(MDCT_EXP, 0, "sau reset")
            await ip.frame((LONG, SINE), (STOP, SINE))

    # DMA gửi thiếu và không có TLAST: IP chờ mãi, SOFT_RESET cứu được.
    await ip.regs.write(CTRL, GO)
    await ip.dma.send(noise()[:1500], last=False)
    for _ in range(3000):
        await ip.fall
    await ip.expect(STATUS, BUSY, "khi chờ phần PCM còn thiếu")
    await ip.soft_reset()
    # START ghi ngay sau SOFT_RESET không bị mất.
    await ip.frame((START, KBD), (LONG, KBD))


@cocotb.test()
async def ip_06c_clear_history(dut):
    """CLEAR xóa lịch sử của cả hai kênh, ở cả ba cách ghi."""
    ip = Accel(dut)
    await ip.setup()

    async def clear_now():
        for _ in range(random.randrange(100, 20000)):
            await ip.fall
        await ip.regs.write(CTRL, CLEAR)
        await ip.expect(STATUS, BUSY, "vì CLEAR lúc bận không phải là lỗi")

    # Mỗi cách bắt đầu từ lịch sử SHORT, KBD, rồi chạy frame STOP, sine. Nếu
    # CLEAR không có tác dụng thì sườn trái của frame đó sẽ khác.
    old, new = (START, KBD), (STOP, SINE)

    await ip.frame(old, old)
    await ip.frame(new, new, clear=1)  # ghi cùng START

    await ip.frame(old, old, clear=1)
    await ip.regs.write(CTRL, CLEAR)  # ghi riêng khi IP đang rảnh
    await ip.expect(STATUS, 0, "vì CLEAR không làm IP chạy")
    ip.golden.reset()
    await ip.frame(new, new)

    # Ghi riêng khi IP đang bận: frame đang chạy không đổi, frame sau mới xóa.
    await ip.frame(old, old, clear=1)
    await ip.frame(new, new, during=clear_now)
    ip.golden.reset()
    await ip.frame(old, old)

    # CLEAR chỉ có tác dụng một lần: frame này phải dùng lịch sử của frame trên.
    await ip.frame(new, new)


@cocotb.test()
async def ip_07_many_frames(dut):
    """IP_FRAMES frame stereo liên tiếp, mọi thứ ngẫu nhiên cùng lúc."""
    ip = Accel(dut)
    await ip.setup()

    # Mỗi kênh đi qua đủ 32 bước chuyển (kiểu khối, dạng cửa sổ), sau đó đi
    # ngẫu nhiên. Hai kênh độc lập với nhau.
    paths = []
    for _ in range(2):
        path = all_transitions()
        while len(path) < IP_FRAMES:
            path.append((random.choice(NEXT[path[-1][0]]),
                         random.getrandbits(1)))
        paths.append(path[:IP_FRAMES])

    for t, (left, right) in enumerate(zip(*paths)):
        # CLEAR theo hai cách: ghi riêng từ trước, hoặc ghi cùng START.
        clear = int(t > 33 and chance(0.1))
        if clear and chance(0.5):
            await ip.regs.write(CTRL, CLEAR)
            await ip.expect(STATUS, 0, "vì CLEAR không làm IP chạy")
            ip.golden.reset()
            clear = 0
        await ip.frame(left, right, pcm=(random_pcm(), random_pcm()),
                       clear=clear, use_irq=chance(0.5),
                       gap=random.choice((0, 0, 0.1)),
                       stall=random.choice((0, 0, 0.1)))
        if t % 10 == 9:
            dut._log.info("%d trên %d frame đã khớp FDK", t + 1, IP_FRAMES)


@cocotb.test()
async def ip_08_interrupt(dut):
    """irq theo đúng IRQ_EN và cờ trong STATUS."""
    ip = Accel(dut)
    await ip.setup()
    regs = ip.regs

    async def expect_irq(value, when):
        await ip.fall
        await ip.fall
        assert dut.irq.value == value, f"irq = {dut.irq.value} {when}"

    # Chạy một frame có cả DONE, ERR_SHORT và ERR_START, chưa xóa cờ nào.
    await regs.write(CTRL, GO)
    await regs.write(CTRL, GO)
    receiver = cocotb.start_soon(ip.dma.receive())
    await ip.dma.send(noise()[:10])
    await with_timeout(receiver, FRAME_TIMEOUT * CLK_NS, "ns")
    await ip.expect(STATUS, DONE | ERR_SHORT | ERR_START, "sau frame lỗi")

    await expect_irq(0, "khi IRQ_EN = 0")
    await regs.write(IRQ_EN, 1)
    await expect_irq(1, "khi cho phép ngắt DONE")
    await regs.write(STATUS, DONE)
    await expect_irq(0, "sau khi xóa DONE")
    await regs.write(IRQ_EN, 2)
    await expect_irq(1, "khi cho phép ngắt lỗi")
    await regs.write(STATUS, ERR_SHORT)
    await expect_irq(1, "khi còn ERR_START")
    await regs.write(STATUS, ERR_START)
    await expect_irq(0, "sau khi xóa hết cờ")
    await ip.expect(STATUS, 0, "sau khi xóa hết cờ")

    # START xóa cờ của frame trước.
    ip.golden.reset()
    await regs.write(CTRL, SOFT_RESET)
    await ip.frame((SHORT, KBD), (SHORT, KBD), use_irq=True)
