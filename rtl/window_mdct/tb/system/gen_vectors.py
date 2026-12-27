"""Tạo dữ liệu mẫu cho mô phỏng cả hệ: PCM vào và phổ chuẩn của FDK.

Chạy trong venv, từ thư mục tb/system:

    python3 gen_vectors.py

Cần có sẵn tb/cocotb/libfdk_mdct.so ("make golden" trong tb/cocotb tạo ra nó).
Kết quả là file vectors.hex, mỗi dòng một số hex 32 bit:

    số frame
    rồi với mỗi frame:
        WIN        giá trị ghi vào thanh ghi WIN
        CLEAR      1 nếu xóa lịch sử cửa sổ trước frame này
        MDCT_EXP   giá trị thanh ghi MDCT_EXP phải có sau frame
        2048 số    PCM, mỗi số chứa hai mẫu 16 bit, mẫu đi trước ở nửa thấp;
                   kênh L trước, kênh R sau, đúng như cách nằm trong DDR
        2048 số    phổ chuẩn, kênh L trước, kênh R sau
"""
import math
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "cocotb"))

from fdk_golden import KBD, LONG, SHORT, SINE, START, STOP, Golden  # noqa: E402

# Kiểu khối và dạng cửa sổ của từng frame: (kênh L, kênh R).
# Mỗi kênh phải đi theo thứ tự hợp lệ: LONG -> START -> SHORT -> STOP -> LONG.
FRAMES = (
    ((LONG, SINE), (LONG, SINE)),    # hai sóng sin, dễ nhận ra trên phổ
    ((START, KBD), (LONG, KBD)),     # từ đây là nhiễu, hai kênh khác nhau
    ((SHORT, KBD), (START, SINE)),
    ((STOP, SINE), (SHORT, KBD)),
)


def sine(freq, amplitude):
    step = 2 * math.pi * freq / 48000
    return [round(amplitude * math.sin(step * n)) for n in range(2048)]


def noise(rng):
    return [rng.randint(-32768, 32767) for _ in range(2048)]


def main():
    rng = random.Random(1)
    golden = Golden()
    words = [len(FRAMES)]
    for t, (left, right) in enumerate(FRAMES):
        if t == 0:
            pcm_l, pcm_r = sine(1000, 29000), sine(3000, 12000)
        else:
            pcm_l, pcm_r = noise(rng), noise(rng)
        exp_l, spec_l = golden.mdct(0, pcm_l, *left)
        exp_r, spec_r = golden.mdct(1, pcm_r, *right)

        words.append(left[0] | left[1] << 2 | right[0] << 8 | right[1] << 10)
        words.append(int(t == 0))
        words.append(exp_l | exp_r << 8)
        pcm = [x & 0xFFFF for x in pcm_l + pcm_r]
        words += [pcm[i] | pcm[i + 1] << 16 for i in range(0, 4096, 2)]
        words += spec_l + spec_r

    path = os.path.join(HERE, "vectors.hex")
    with open(path, "w") as f:
        f.writelines("%08x\n" % word for word in words)
    print("%s: %d frame stereo" % (path, len(FRAMES)))


if __name__ == "__main__":
    main()
