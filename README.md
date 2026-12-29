# Bộ mã hóa AAC-LC theo hướng HW/SW co-design trên PYNQ-Z2

## 1. Tóm tắt

### Công việc thực hiện

Repo xây dựng bộ mã hóa âm thanh AAC-LC, chia việc giữa phần mềm (ARM, phía PS) và phần cứng (FPGA, phía PL) trên board PYNQ-Z2.

- **Đầu vào:** file WAV 48 kHz, stereo, 16-bit
- **Đầu ra:** AAC-LC, định dạng ADTS (`.aac`), 64–128 kbps
- **Phần cứng:** viết bằng VHDL, mô phỏng bằng QuestaSim và Vivado Simulator, tổng hợp bằng Vivado

Các việc chính:

1. Khảo sát các bộ mã hóa AAC mã nguồn mở để chọn mô hình tham chiếu.
2. Thiết kế kiến trúc HW/SW, đưa phần lớn thuật toán xuống phần cứng.
3. Viết RTL từng khối và kiểm chứng với phần mềm.
4. Ghép hệ thống và chạy trên board.

| Hạng mục | Trạng thái |
|---|---|
| Khảo sát FAAC (LC, HE-AAC v1) và FDK-AAC (LC) | Xong |
| RTL khối cửa sổ + MDCT (`mdct_core`) | Xong, khớp từng bit với FDK-AAC |
| IP `aac_accel` bản 1 (AXI, chỉ có MDCT) | Xong, qua hết các bài mô phỏng |
| Hệ PS + DMA + `aac_accel` | Đã tổng hợp, đạt 100 MHz |
| Block switching, M/S, scalefactor, lượng tử hóa, Huffman, ADTS | Đã phân tích thuật toán, chưa viết RTL |
| Chạy trên board | Chưa làm |

### Cấu trúc repo

```
├── input/                  tín hiệu thử
│   ├── sqam_raw/           file FLAC gốc của bộ EBU SQAM
│   └── wav48k/             12 file WAV 48 kHz: 8 file SQAM, 4 file tổng hợp (syn_*)
├── out/                    kết quả khảo sát (chỉ lưu file CSV)
│   ├── faac/               faac_all.csv, faac_time.csv
│   ├── faac_he/            faac_he.csv
│   └── fdk/                fdk_all.csv
├── patches/                patch bật/tắt từng công cụ của FDK-AAC qua biến môi trường
├── scripts/                script build, khảo sát và đo chất lượng
├── rtl/window_mdct/        phần cứng
│   ├── rtl/                VHDL: mdct_core và IP aac_accel
│   ├── fft_radix2_core/    khối FFT radix-2 dùng trong MDCT
│   ├── tb/                 testbench: VHDL, cocotb, mô phỏng cả hệ thống
│   └── syn/                script Tcl tạo block design và tổng hợp
└── docs/                   hình vẽ dùng trong README
```

## 2. Mô hình triển khai

### a. Mô hình tham chiếu

#### Mô hình đề xuất

Mô hình tham chiếu được chọn là **FAAC 3.0.1, cấu hình AAC-LC**, vì:

- **Gọn hơn:** phần mã hóa AAC-LC khoảng 6,9 nghìn dòng, còn thư viện mã hóa của FDK-AAC khoảng 34,4 nghìn dòng.
- **Hợp với phần cứng:** dữ liệu đi một chiều qua các khối. Scalefactor được tính thẳng từ năng lượng băng tần, còn sai lệch bitrate được bù ở frame sau. FDK-AAC phải lặp để tìm scalefactor.
- **Chất lượng đủ tốt:** điểm ViSQOL ở 64–128 kbps không thấp hơn FDK-AAC trong khảo sát bên dưới.

Các công cụ AAC được giữ hoặc bỏ dựa trên khảo sát:

| Công cụ | Quyết định | Thay đổi MOS khi tắt (FAAC, trung bình) |
|---|---|---|
| M/S stereo | Giữ | −0,025 (tệ nhất −0,11, file giọng nói) |
| Block switching | Giữ | −0,013 (tệ nhất −0,13, file castanets) |
| TNS | Bỏ | 0,00 |
| PNS | Bỏ | −0,013 (tệ nhất −0,32, một file ở 64 kbps) |
| Intensity stereo | Bỏ | Không tắt riêng. Khi ép dùng, MOS giảm 0,013 |

FDK-AAC vẫn được dùng làm chuẩn so sánh từng bit cho khối MDCT, vì FDK-AAC tính bằng số nguyên. Hai bộ mã hóa dùng chung dạng cửa sổ, nên khối MDCT này dùng lại được cho FAAC.

So lieu kiem thu dua tren cac file CSV trong out/...
#### Các công trình kiểm thử

| Bộ mã hóa | Phiên bản | Số học | Đã khảo sát |
|---|---|---|---|
| [FAAC](https://github.com/FreewareAdvancedAudio/faac) | 3.0.1 | Số thực | AAC-LC: 9 cấu hình × 5 bitrate × 12 file. HE-AAC v1: 7 bitrate × 12 file |
| [FDK-AAC](https://github.com/mstorsjo/fdk-aac) | 3.0.0 | Số nguyên | AAC-LC: 8 cấu hình × 5 bitrate × 12 file |
| [FFmpeg](https://github.com/FFmpeg/FFmpeg) | n9.1 | Số thực | Chưa khảo sát, chỉ dùng để giải mã |

Cách đo: mã hóa ở bitrate cố định (CBR), giải mã bằng FFmpeg, bù độ trễ rồi so với file gốc. Các chỉ số gồm bitrate thực, SNR, segSNR, điểm MOS-LQO của ViSQOL, thời gian mã hóa và bộ nhớ.
Co the khao sat them mot so thang do chat luong Peaq,...
#### Kết quả so sánh

Chất lượng, trung bình trên 8 file SQAM ở cấu hình mặc định:

| Bitrate đặt (kbps) | FAAC LC: MOS / SNR (dB) | FDK-AAC LC: MOS / SNR (dB) | FAAC HE-AAC v1: MOS |
|---|---|---|---|
| 64 | 4,18 / 19,7 | 4,07 / 17,5 | 4,42 |
| 80 | 4,41 / 21,7 | 4,27 / 20,3 | 4,43 |
| 96 | 4,55 / 23,5 | 4,30 / 23,2 | 4,43 |
| 112 | 4,57 / 26,2 | 4,45 / 27,6 | 4,43 |
| 128 | 4,60 / 27,7 | 4,46 / 29,3 | 4,43 |

Độ phức tạp, đo trên máy chủ x86 với 12 file:

| Tiêu chí | FAAC LC | FDK-AAC LC |
|---|---|---|
| Thời gian mã hóa / độ dài âm thanh | 0,0028 | 0,0121 |
| Bộ nhớ đỉnh | 3,4 MB | 4,5 MB |
| Độ trễ | 1024 mẫu | 2048 mẫu |

Nhận xét:

- FAAC nhanh hơn FDK-AAC khoảng 4 lần và dùng ít bộ nhớ hơn.
- Điểm MOS cao hơn của FAAC phần lớn do FAAC giữ dải tần rộng hơn ở cấu hình mặc định. Khi giới hạn FAAC ở 16 kHz, mức hơn ở 128 kbps chỉ còn 0,05. Bitrate thực của FAAC cũng cao hơn mức đặt khoảng 2,6 kbps.
- HE-AAC v1 có lợi rõ ở 64 kbps trở xuống. Từ 96 kbps, AAC-LC tốt hơn, nên đồ án chọn AAC-LC.
- Kết quả mới dựa trên ViSQOL, chưa kiểm tra bằng PEAQ hoặc nghe thử.

Số liệu đầy đủ nằm trong `out/`. Thời gian và bộ nhớ của FAAC phải lấy từ `faac_time.csv`, vì các cột `t_user_s`, `rtf`, `mem_kb` trong `faac_all.csv` bị đo sai.

### b. Kiến trúc HW/SW codesign

![Kiến trúc HW/SW đề xuất](docs/kien_truc_hw_sw.png)

Trong hình, màu xanh lá là phần đã có, màu xanh dương là IP của Xilinx, màu trắng là phần sẽ làm mới hoặc mở rộng.

| Phía | Nhiệm vụ |
|---|---|
| PS (phần mềm) | Đọc file WAV, gửi PCM và nhận frame, điều khiển IP, điều khiển bitrate (ABR), ghi file `.aac` |
| PL (phần cứng) | Block switching, cửa sổ + MDCT, M/S và năng lượng băng tần, target + scalefactor, lượng tử hóa, Huffman, ghép bit và header ADTS |

Trình tự xử lý một frame:

1. PS ghi mức chất lượng (`QUALITY`) và gửi 1024 mẫu mới của mỗi kênh vào TX FIFO.
2. Block switching chọn kiểu khối, `mdct_core` tính phổ của kênh trái và kênh phải.
3. Khối M/S tính năng lượng băng tần, từ đó suy ra scalefactor của từng băng.
4. Phổ được lượng tử hóa, mã Huffman rồi ghép thành frame ADTS.
5. IP báo ngắt. PS đọc frame, ghi ra file và tính `QUALITY` cho frame sau.

Mỗi frame dài 21,3 ms, tương đương khoảng 2,13 triệu chu kỳ ở 100 MHz. MDCT cho cả hai kênh chỉ cần khoảng 29 nghìn chu kỳ, nên các khối phía sau có thể chạy tuần tự để tiết kiệm tài nguyên.

Hệ thống hiện có trong `rtl/` là bản trung gian: PS nối với `aac_accel` qua AXI DMA và IP mới chỉ có MDCT. AXI4-Stream FIFO trong hình sẽ thay DMA khi ghép đủ các khối.

## 3. Kết quả

### Kiểm chứng RTL

| Đối tượng | Cách kiểm tra | Kết quả |
|---|---|---|
| `mdct_core` | Testbench VHDL, so với công thức MDCT trong chuẩn ISO | Đạt 31/31 frame, SNR 86,9–94 dB |
| `mdct_core` | cocotb, so với FDK-AAC 3.0.0 | Đạt 11/11 bài, khớp từng bit |
| `aac_accel` bản 1 | cocotb qua giao tiếp AXI, có bài chạy 100 frame stereo | Đạt 9/9 bài, khớp từng bit với FDK-AAC |

### Tổng hợp trên XC7Z020 ở 100 MHz

| | `mdct_core` | Cả hệ PS + DMA + `aac_accel` bản 1 |
|---|---|---|
| WNS (setup) | +0,746 ns | +0,512 ns |
| WHS (hold) | +0,093 ns | +0,024 ns |
| LUT | 3217 | 7250 (13,6%) |
| Flip-flop | 1734 | 7380 (6,9%) |
| BRAM | 10 | 12 (8,6%) |
| DSP | 27 | 27 (12,3%) |

Cả hai đều đạt 100 MHz. Số liệu của `mdct_core` lấy khi tổng hợp riêng khối này.

### Việc tiếp theo

1. Xây dựng mô hình số nguyên cho các khối sau MDCT, so chất lượng với FAAC gốc.
2. Viết RTL cho các khối còn lại và ghép vào `aac_accel`.
3. Mô phỏng cả hệ thống, sau đó chạy trên board PYNQ-Z2.

## 4. Tài liệu tham khảo

**Chuẩn**

1. ISO/IEC 14496-3, *Information technology – Coding of audio-visual objects – Part 3: Audio*.
2. 3GPP TS 26.403, đặc tả phần mã hóa AAC của bộ mã hóa Enhanced aacPlus. [Trang 3GPP](https://www.3gpp.org/DynaReport/26403.htm)

**Bài báo**

3. Y.-C. Lu, C.-F. Shen, C.-K. Chen, "A novel hardware accelerator architecture for MPEG-2/4 AAC encoder," *IEEE ICME*, 2004, pp. 1139–1142. [DOI](https://doi.org/10.1109/ICME.2004.1394418)
4. T.-H. Tsai, S.-W. Huang, L.-G. Chen, "Design of a low power psycho-acoustic model co-processor for MPEG-2/4 AAC LC stereo encoder," *IEEE ISCAS*, 2003, pp. 552–555.
5. M. S. Ibraheem, K. Hachicha, O. Romain, "Fast and Parallel AAC Decoder Architecture for a DRM30 Receiver," *IEEE Access*, vol. 5, pp. 14638–14646, 2017. [DOI](https://doi.org/10.1109/ACCESS.2017.2731902)
6. X. Shao, S. G. Johnson, "Type-IV DCT, DST, and MDCT algorithms with reduced numbers of arithmetic operations." [arXiv:0708.4399](https://arxiv.org/abs/0708.4399)
7. M. Chinen và cộng sự, "ViSQOL v3: An Open Source Production Ready Objective Speech and Audio Metric," 2020. [arXiv:2004.09584](https://arxiv.org/abs/2004.09584)

**Mã nguồn và dữ liệu**

8. FAAC 3.0.1. [GitHub](https://github.com/FreewareAdvancedAudio/faac)
9. FDK-AAC 3.0.0. [GitHub](https://github.com/mstorsjo/fdk-aac)
10. FFmpeg n9.1. [GitHub](https://github.com/FFmpeg/FFmpeg)
11. ViSQOL. [GitHub](https://github.com/google/visqol)
12. EBU SQAM CD, bộ âm thanh thử, chỉ dùng cho nghiên cứu và phi thương mại. [Trang EBU](https://tech.ebu.ch/publications/sqamcd)
13. AMD/Xilinx PG080, *AXI4-Stream FIFO*. [Tài liệu](https://docs.amd.com/r/en-US/pg080-axi-fifo-mm-s/Introduction)
