# -*- coding: utf-8 -*-
"""
measure_all.py - Tính các chỉ số khách quan cho 1 file AAC đã mã hóa.

Cách dùng:
    python3 measure_all.py <ref.wav> <dec.wav> <file.aac> <t_user_s>

    ref.wav   : file WAV gốc (48 kHz, 16-bit, stereo)
    dec.wav   : file WAV sau khi giải mã file AAC (bằng ffmpeg)
    file.aac  : file AAC do encoder tạo ra (dùng để tính bitrate thực tế)
    t_user_s  : thời gian mã hóa (giây), do survey_all.sh đo bằng date +%s%N

Kết quả in ra 1 dòng CSV (survey_all.sh ghép vào bảng):
    kbps,mse,snr_db,segsnr_db,t_user_s,rtf,delay_mau
    (delay_mau = số mẫu trễ của encoder mà bước 2 đo được)

Ghi chú: encoder AAC thêm một đoạn trễ (priming, khoảng 1024-2112 mẫu) vào đầu
file giải mã. Nếu không bù độ trễ này thì hai tín hiệu bị lệch nhau và MSE/SNR
sai hoàn toàn, nên bước 2 dưới đây phải căn lại trước khi so sánh.
"""
import sys
import wave
import numpy as np


# ---------------------------------------------------------------------------
# Hàm đọc file WAV 16-bit -> mảng số thực trong khoảng [-1, 1)
# ---------------------------------------------------------------------------
def doc_wav(duong_dan):
    w = wave.open(duong_dan)
    fs = w.getframerate()            # tần số lấy mẫu (48000)
    so_kenh = w.getnchannels()       # 2 kênh (stereo)
    so_mau = w.getnframes()          # số mẫu trên mỗi kênh
    du_lieu = w.readframes(so_mau)   # dữ liệu thô dạng byte
    w.close()

    # byte -> số nguyên 16-bit -> mảng [số mẫu, số kênh]
    x = np.frombuffer(du_lieu, dtype=np.int16).reshape(-1, so_kenh)
    # chuẩn hóa về [-1, 1) để MSE không phụ thuộc số bit
    x = x.astype(np.float64) / 32768.0
    return x, fs


# ---------------------------------------------------------------------------
# Bước 1: đọc tham số dòng lệnh và 2 file WAV
# ---------------------------------------------------------------------------
file_goc = sys.argv[1]
file_giai_ma = sys.argv[2]
file_aac = sys.argv[3]
t_ma_hoa = float(sys.argv[4])        # thời gian mã hóa (s)

goc, fs = doc_wav(file_goc)
giai_ma, _ = doc_wav(file_giai_ma)

# ---------------------------------------------------------------------------
# Bước 2: tìm độ trễ của encoder bằng tương quan chéo
#   - Chỉ lấy kênh trái, 3 giây đầu cho nhanh.
#   - Tương quan chéo tính qua FFT: corr = IFFT( FFT(dec) * conj(FFT(ref)) ).
#   - Vị trí đỉnh của corr chính là số mẫu file giải mã bị trễ so với gốc.
#   - Chỉ tìm trong 4096 mẫu đầu vì trễ AAC không vượt quá mức này.
# ---------------------------------------------------------------------------
L = min(len(goc), len(giai_ma), 3 * fs)
a = goc[:L, 0]
b = giai_ma[:L, 0]
tuong_quan = np.fft.irfft(np.fft.rfft(b, 2 * L) * np.conj(np.fft.rfft(a, 2 * L)))
do_tre = int(np.argmax(tuong_quan[:4096]))

# Cắt cho hai tín hiệu thẳng hàng và cùng độ dài
n = min(len(goc), len(giai_ma) - do_tre)
ref = goc[:n]                                # tín hiệu gốc
deg = giai_ma[do_tre:do_tre + n]             # tín hiệu giải mã đã bù trễ
sai_so = ref - deg                           # nhiễu do mã hóa

# ---------------------------------------------------------------------------
# Bước 3: độ méo tín hiệu
#   MSE    = trung bình (ref - deg)^2                       (càng nhỏ càng tốt)
#   SNR    = 10*log10( công suất tín hiệu / MSE )  [dB]     (càng lớn càng tốt)
#   segSNR = SNR tính riêng từng frame 1024 mẫu rồi lấy trung bình;
#            bỏ frame im lặng, kẹp mỗi frame trong [-10, 80] dB để frame
#            gần im lặng không làm lệch kết quả.
# ---------------------------------------------------------------------------
mse = np.mean(sai_so ** 2)
snr = 10 * np.log10(np.mean(ref ** 2) / mse)

FRAME = 1024
so_frame = n // FRAME
cong_suat_tin_hieu = np.sum(ref[:so_frame * FRAME].reshape(so_frame, -1) ** 2, axis=1)
cong_suat_nhieu = np.sum(sai_so[:so_frame * FRAME].reshape(so_frame, -1) ** 2, axis=1) + 1e-20
frame_co_tieng = cong_suat_tin_hieu > 1e-8
snr_tung_frame = 10 * np.log10(cong_suat_tin_hieu[frame_co_tieng] / cong_suat_nhieu[frame_co_tieng])
segsnr = np.mean(np.clip(snr_tung_frame, -10, 80))

# ---------------------------------------------------------------------------
# Bước 4: hiệu quả nén và độ phức tạp
#   kbps = kích thước file AAC (bit) / độ dài audio (s) / 1000
#   rtf  = thời gian mã hóa / độ dài audio  (rtf < 1 là nhanh hơn thời gian thực)
# ---------------------------------------------------------------------------
do_dai_audio = len(goc) / fs                        # giây
with open(file_aac, 'rb') as f:
    so_byte = len(f.read())
kbps = so_byte * 8 / do_dai_audio / 1000
rtf = t_ma_hoa / do_dai_audio

# ---------------------------------------------------------------------------
# In kết quả (1 dòng CSV)
# ---------------------------------------------------------------------------
print(f"{kbps:.2f},{mse:.4e},{snr:.2f},{segsnr:.2f},{t_ma_hoa:.4f},{rtf:.6f},{do_tre}")
