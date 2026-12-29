# Kết quả khảo sát bộ mã hóa AAC

Thư mục này chứa kết quả khảo sát FAAC 3.0.1 (AAC-LC, HE-AAC v1) và FDK-AAC 3.0.0 (AAC-LC). Mỗi dòng trong file CSV là một lần mã hóa một file WAV với một cấu hình và một bitrate. Cách chạy lại nằm trong [scripts/README.md](../scripts/README.md).

| File | Nội dung | Số dòng dữ liệu |
|---|---|---|
| `faac/faac_all.csv` | FAAC LC: 9 cấu hình × 5 bitrate × 12 file | 540 |
| `faac/faac_time.csv` | Thời gian và bộ nhớ của FAAC LC, đo lại | 540 |
| `faac_he/faac_he.csv` | FAAC HE-AAC v1 (7 bitrate) và LC (32, 48 kbps) × 12 file | 108 |
| `fdk/fdk_all.csv` | FDK-AAC LC: 8 cấu hình × 5 bitrate × 12 file | 480 |

Các file `fdk/fdk_<cấu hình>.csv` là từng phần của `fdk_all.csv`. Các file `faac/faac_survey*.csv` và `faac/faac_rd.csv` thuộc đợt khảo sát đầu, chưa có điểm ViSQOL, nên không dùng trong phần tóm tắt.

## 1. Ý nghĩa và công thức các chỉ số

Ký hiệu: $x$ là tín hiệu gốc, $y$ là tín hiệu sau khi mã hóa và giải mã, $N$ là tổng số giá trị mẫu của cả hai kênh. Mẫu 16-bit được chia cho 32768 để nằm trong khoảng $[-1, 1)$. Code trích từ [`scripts/measure_all.py`](../scripts/measure_all.py), có rút gọn cho dễ đọc.

### Bitrate thực: `kbps`

Số bit trung bình cho mỗi giây âm thanh, tính theo kích thước file `.aac` (gồm cả header ADTS). Càng nhỏ thì nén càng nhiều.

```math
\text{kbps} = \frac{8 \times \text{số byte của file .aac}}{1000 \times \text{độ dài âm thanh (giây)}}
```

```python
do_dai_audio = len(goc) / fs
kbps = so_byte * 8 / do_dai_audio / 1000
```

### Độ trễ: `delay_mau`

Số mẫu mà tín hiệu giải mã bị trễ so với tín hiệu gốc. Đây là vị trí mà tương quan chéo của hai tín hiệu lớn nhất, tính trên kênh trái trong 3 giây đầu.

```math
d = \arg\max_{k} \sum_{n} y[n+k]\, x[n]
```

```python
tuong_quan = np.fft.irfft(np.fft.rfft(b, 2 * L) * np.conj(np.fft.rfft(a, 2 * L)))
do_tre = int(np.argmax(tuong_quan[:4096]))
```

Tương quan được tính qua FFT cho nhanh. Script chỉ tìm trong 4096 mẫu đầu (8192 mẫu với HE-AAC). Độ trễ này được bù trước khi tính MSE và SNR:

```python
ref = goc[:n]
deg = giai_ma[do_tre:do_tre + n]
sai_so = ref - deg
```

### Sai số bình phương trung bình: `mse`

Độ lệch trung bình giữa tín hiệu gốc và tín hiệu giải mã. Càng nhỏ càng tốt.

```math
\text{MSE} = \frac{1}{N} \sum_{n} \left( x[n] - y[n+d] \right)^2
```

```python
mse = np.mean(sai_so ** 2)
```

### Tỉ số tín hiệu trên nhiễu: `snr_db`

So công suất tín hiệu với công suất sai số trên cả file, tính bằng dB. Càng lớn càng tốt.

```math
\text{SNR} = 10 \log_{10} \frac{\frac{1}{N}\sum_{n} x[n]^2}{\text{MSE}}
```

```python
snr = 10 * np.log10(np.mean(ref ** 2) / mse)
```

### SNR theo đoạn: `segsnr_db`

Tính SNR riêng cho từng đoạn 1024 mẫu rồi lấy trung bình, nên phản ánh cả những đoạn nhỏ tiếng. Các đoạn im lặng bị bỏ qua, còn SNR của mỗi đoạn được giới hạn trong khoảng từ −10 đến 80 dB. $M$ là số đoạn có tiếng.

```math
\text{segSNR} = \frac{1}{M} \sum_{m=1}^{M} 10 \log_{10} \frac{\sum_{n \in m} x[n]^2}{\sum_{n \in m} \left( x[n] - y[n+d] \right)^2}
```

```python
cong_suat_tin_hieu = np.sum(ref[:so_frame * FRAME].reshape(so_frame, -1) ** 2, axis=1)
cong_suat_nhieu = np.sum(sai_so[:so_frame * FRAME].reshape(so_frame, -1) ** 2, axis=1) + 1e-20
frame_co_tieng = cong_suat_tin_hieu > 1e-8
snr_tung_frame = 10 * np.log10(cong_suat_tin_hieu[frame_co_tieng] / cong_suat_nhieu[frame_co_tieng])
segsnr = np.mean(np.clip(snr_tung_frame, -10, 80))
```

### Điểm chất lượng nghe: `mos_lqo`

Điểm do ViSQOL v3 dự đoán, trong thang từ 1 (kém) đến 5 (rất tốt). ViSQOL so sánh phổ theo thời gian của hai file, rồi dùng một mô hình học máy (SVR) để đổi độ giống nhau thành điểm. Đây là chỉ số chính, vì các chỉ số dựa trên sai số dạng sóng như SNR không phản ánh đúng cảm nhận của tai. Chi tiết trong bài báo [ViSQOL v3](https://arxiv.org/abs/2004.09584).

```bash
visqol --reference_file goc.wav --degraded_file giai_ma.wav \
       --similarity_to_quality_model libsvm_nu_svr_model.txt
```

### Thời gian mã hóa: `t_user_s` và `rtf`

`t_user_s` là thời gian chạy bộ mã hóa (giây), lấy lần nhanh nhất trong 3 lần. `rtf` là tỉ lệ so với độ dài âm thanh. RTF nhỏ hơn 1 nghĩa là nhanh hơn thời gian thực.

```math
\text{RTF} = \frac{\min(t_1, t_2, t_3)}{\text{độ dài âm thanh (giây)}}
```

```bash
t0=$(date +%s%N)          # nano giây
faac ...                  # hoặc aac-enc
t1=$(date +%s%N)          # t = (t1 - t0) / 1e9
```

```python
rtf = t_ma_hoa / do_dai_audio
```

### Bộ nhớ đỉnh: `mem_kb`

Lượng RAM lớn nhất mà bộ mã hóa dùng (KB), đo bằng `/usr/bin/time -f "%M"`.

> **Lưu ý:** trong `faac_all.csv`, ba cột `t_user_s`, `rtf`, `mem_kb` bị đo sai, vì bản script cũ thiếu cờ `--overwrite`. Phải lấy thời gian và bộ nhớ của FAAC LC từ `faac_time.csv` (cột `t_s`, `mem_kb`).

## 2. Tóm tắt kết quả

Chất lượng là trung bình trên 8 file SQAM. Bốn file tổng hợp (`syn_*`) không được tính, vì SNR và ViSQOL kém tin cậy trên tín hiệu sin, quét tần và nhiễu. RTF và bộ nhớ là trung bình trên cả 12 file. "MOS thấp nhất" là điểm của file SQAM kém nhất.

### FAAC, AAC-LC (cấu hình `full`)

| Bitrate đặt | kbps thực | SNR (dB) | segSNR (dB) | MOS | MOS thấp nhất | RTF |
|---|---|---|---|---|---|---|
| 64 | 66,5 | 19,7 | 24,1 | 4,18 | 3,82 | 0,0025 |
| 80 | 82,5 | 21,7 | 26,0 | 4,41 | 4,08 | 0,0026 |
| 96 | 98,6 | 23,5 | 27,5 | 4,55 | 4,13 | 0,0027 |
| 112 | 114,6 | 26,2 | 30,5 | 4,57 | 4,16 | 0,0031 |
| 128 | 130,6 | 27,7 | 31,9 | 4,60 | 4,26 | 0,0032 |

Bộ nhớ khoảng 3,4 MB, độ trễ 1024 mẫu.

### FAAC, HE-AAC v1 so với AAC-LC

| Bitrate đặt | kbps thực (HE) | MOS HE | MOS LC | Chênh lệch | Số file HE tốt hơn |
|---|---|---|---|---|---|
| 32 | 33,3 | 4,24 | 4,06 | +0,17 | 8/8 |
| 48 | 49,3 | 4,37 | 4,13 | +0,25 | 8/8 |
| 64 | 65,4 | 4,42 | 4,18 | +0,25 | 7/8 |
| 80 | 81,5 | 4,43 | 4,41 | +0,02 | 4/8 |
| 96 | 97,5 | 4,43 | 4,55 | −0,11 | 2/8 |
| 112 | 113,6 | 4,43 | 4,57 | −0,14 | 0/8 |
| 128 | 129,7 | 4,43 | 4,60 | −0,17 | 0/8 |

Bộ nhớ khoảng 3,5 MB, độ trễ 3042 mẫu. Không so HE với LC bằng SNR, vì SBR tái tạo dải cao bằng tham số chứ không giữ dạng sóng.

### FDK-AAC, AAC-LC (cấu hình `full`)

| Bitrate đặt | kbps thực | SNR (dB) | segSNR (dB) | MOS | MOS thấp nhất | RTF |
|---|---|---|---|---|---|---|
| 64 | 64,1 | 17,5 | 23,6 | 4,07 | 3,62 | 0,0114 |
| 80 | 80,2 | 20,3 | 26,6 | 4,27 | 3,99 | 0,0120 |
| 96 | 96,2 | 23,2 | 28,9 | 4,30 | 4,04 | 0,0123 |
| 112 | 112,2 | 27,6 | 31,1 | 4,45 | 4,24 | 0,0123 |
| 128 | 128,2 | 29,3 | 32,4 | 4,46 | 4,27 | 0,0126 |

Bộ nhớ khoảng 4,5 MB, độ trễ 2048 mẫu.

### Ảnh hưởng của từng công cụ

Chênh lệch so với cấu hình `full`, trung bình trên 8 file SQAM và 5 bitrate. Số âm nghĩa là kém hơn `full`.

| Cấu hình | FAAC: ΔMOS | FAAC: ΔSNR (dB) | FDK: ΔMOS | FDK: ΔSNR (dB) |
|---|---|---|---|---|
| `notns` (tắt TNS) | 0,00 | 0,0 | +0,01 | +1,5 |
| `nopns` (tắt PNS) | −0,01 | −0,1 | +0,01 | +1,4 |
| `ms` (ép M/S) | 0,00 | +0,4 | | |
| `is` (ép intensity stereo) | −0,01 | −4,6 | | |
| `noms` (tắt M/S) | | | −0,04 | −0,9 |
| `nois` (tắt intensity stereo) | | | 0,00 | 0,0 |
| `lr` (tách riêng L/R) | −0,03 | −1,2 | −0,04 | −0,9 |
| `longonly` (chỉ khối dài) | −0,01 | +0,6 | −0,01 | −0,5 |
| `shortonly` (chỉ khối ngắn) | −0,09 | −3,0 | | |
| `bw16k` (băng thông 16 kHz) | −0,02 | +0,1 | | |
| `noab` (tắt afterburner) | | | 0,00 | −2,9 |

Giá trị trung bình che mất vài trường hợp đáng chú ý:

- **Khối ngắn:** với castanets (`sqam_27`), bỏ khối ngắn làm FAAC giảm tới 0,13 MOS.
- **M/S:** với giọng nói (`sqam_50`), bỏ M/S làm FAAC giảm tới 0,11 và FDK-AAC giảm tới 0,16 MOS.
- **PNS:** ảnh hưởng không đều. Tắt PNS làm FAAC giảm 0,32 MOS ở một file nhưng tăng 0,28 ở file khác.
- **Băng thông:** ở 64 kbps, mở FAAC lên 16 kHz tăng MOS từ 4,18 lên 4,35. Ở 128 kbps, giới hạn 16 kHz làm MOS giảm từ 4,60 xuống 4,51.
- **TNS trên FDK-AAC:** `notns` tắt luôn cả PNS, nên không phải ảnh hưởng của riêng TNS.
- **Afterburner:** tắt đi thì FDK-AAC nhanh hơn khoảng 40% mà MOS không đổi.

## 3. Kết luận

1. **Chọn FAAC 3.0.1 AAC-LC làm mô hình tham chiếu.** Ở cùng bitrate đặt, FAAC có MOS cao hơn FDK-AAC từ 0,11 đến 0,25, chạy nhanh hơn khoảng 4 lần, dùng ít bộ nhớ hơn khoảng 25% và có độ trễ bằng một nửa.
2. **Không nên kết luận thuật toán của FAAC cho chất lượng tốt hơn.** FAAC giữ dải tần rộng hơn và dùng nhiều hơn mức đặt khoảng 2,6 kbps. Khi giới hạn FAAC ở 16 kHz, mức hơn ở 112 và 128 kbps chỉ còn 0,03–0,05 MOS. Từ 112 kbps, SNR của FDK-AAC cao hơn. Lý do chính để chọn FAAC là đơn giản hơn mà chất lượng không thua.
3. **Giữ M/S và block switching.** Mức giảm trung bình khi bỏ chúng nhỏ, nhưng rõ ở giọng nói và âm thanh có xung.
4. **Bỏ TNS, PNS và intensity stereo.** Chúng gần như không cải thiện MOS trung bình trong khảo sát này nhưng làm phần cứng phức tạp hơn.
5. **Không làm HE-AAC v1.** HE-AAC tốt hơn rõ ở 64 kbps trở xuống, nhưng từ 96 kbps thì kém AAC-LC. Với mục tiêu 64–128 kbps, AAC-LC là đủ. HE-AAC còn cần thêm khối SBR và có độ trễ gấp 3 lần.

**Giới hạn của khảo sát:** chất lượng mới đo bằng ViSQOL trên 8 file, chưa có PEAQ hoặc nghe thử. Thời gian đo trên máy chủ x86, không đại diện cho CPU ARM trên board.
