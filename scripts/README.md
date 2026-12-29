# Script khảo sát bộ mã hóa AAC

Thư mục này chứa các script dùng để build, khảo sát và đo chất lượng hai bộ mã hóa FAAC 3.0.1 và FDK-AAC 3.0.0 trên 12 file WAV trong `input/wav48k/`.

## Danh sách chương trình

| File | Bộ mã hóa | Chức năng | Kết quả |
|---|---|---|---|
| `build_fdk.sh` | FDK-AAC | Áp patch trong `patches/` rồi build và cài FDK-AAC | `install/bin/aac-enc` |
| `survey_all.sh` | FAAC LC | Khảo sát 9 cấu hình × 5 bitrate × 12 file | `out/faac/faac_all.csv` |
| `survey_he_faac.sh` | FAAC HE-AAC v1 | Khảo sát HE-AAC v1 ở 32–128 kbps, thêm LC ở 32 và 48 kbps | `out/faac_he/faac_he.csv` |
| `survey_all_fdk.sh` | FDK-AAC LC | Khảo sát 8 cấu hình × 5 bitrate × 12 file | `out/fdk/fdk_<cấu hình>.csv` |
| `do_thoi_gian_faac.sh` | FAAC LC | Chỉ đo lại thời gian mã hóa và bộ nhớ | `out/faac/faac_time.csv` |
| `measure_all.py` | Cả hai | Tính các chỉ số cho một file. Các script khảo sát tự gọi file này | Một dòng CSV |
| `callgraph_faac.sh` | FAAC LC | Đo tỉ lệ tính toán của từng hàm, vẽ sơ đồ gọi hàm | `out/faac/callgraph/` |
| `callgraph_fdk.sh` | FDK-AAC LC | Như trên, cho FDK-AAC | `out/fdk/callgraph_a1/` |

## Chuẩn bị

Các script dùng đường dẫn cố định, nên cần bố trí thư mục như sau:

```
~/my_workspace/AAC/
├── input/wav48k/              12 file WAV
├── patches/                   patch của FDK-AAC
├── scripts/                   thư mục này
├── install/bin/               faac, aac-enc, ffmpeg sau khi build
├── Ref_model/fdk-aac-3.0.0/   mã nguồn FDK-AAC
└── Ref_model/visqol/          ViSQOL đã build
```

Mã nguồn trong `Ref_model/` không nằm trong repo, cần tải từ trang của từng dự án. Python cần có `numpy`. Riêng hai script callgraph cần thêm `valgrind`, `graphviz` và `gprof2dot`.

Mọi lệnh bên dưới đều chạy từ thư mục gốc:

```bash
cd ~/my_workspace/AAC
```

## Cách chạy

### Build FDK-AAC

```bash
bash scripts/build_fdk.sh          # bản thường, cài vào install/
bash scripts/build_fdk.sh prof     # bản để phân tích hàm, cài vào install-prof/
```

Cần cmake 3.10 trở lên. Script tự xóa thư mục build cũ và không áp lại patch nếu đã áp rồi.

### Khảo sát toàn bộ

Mỗi script chạy nhiều giờ vì ViSQOL khá chậm, nên chạy nền:

```bash
nohup bash scripts/survey_all.sh > survey_all.log 2>&1 &
nohup bash scripts/survey_he_faac.sh > survey_he.log 2>&1 &
nohup bash scripts/survey_all_fdk.sh > survey_fdk.log 2>&1 &
```

| Script | Số lần đo | Thời gian ước tính |
|---|---|---|
| `survey_all.sh` | 540 |  |
| `survey_he_faac.sh` | 108 | |
| `survey_all_fdk.sh` | 480 | |

Nên chạy lần lượt từng script, vì chạy song song làm số đo thời gian kém chính xác. Mỗi lần chạy sẽ ghi đè file CSV cũ. Khi xong, log có dòng `HOAN THANH`.

`survey_all_fdk.sh` có thể chạy riêng vài cấu hình, và ghi mỗi cấu hình ra một file. Sau khi chạy xong thì gộp lại:

```bash
bash scripts/survey_all_fdk.sh full notns

rm -f out/fdk/fdk_all.csv
awk 'FNR>1 || NR==1' out/fdk/fdk_*.csv > out/fdk/tam.csv
mv out/fdk/tam.csv out/fdk/fdk_all.csv
```

### Đo lại thời gian và bộ nhớ của FAAC

```bash
bash scripts/do_thoi_gian_faac.sh
```

Script không chạy ViSQOL nên chỉ mất vài phút.

### Đo một file

```bash
mkdir -p out/test
IN=input/wav48k/sqam_27_48k.wav
faac --overwrite --object-type lc -b 96 --cbr -o out/test/a.aac $IN
ffmpeg -v error -y -i out/test/a.aac out/test/a.wav
python3 scripts/measure_all.py $IN out/test/a.wav out/test/a.aac 1.0
```

Tham số cuối là thời gian mã hóa tính bằng giây. Ở đây `1.0` là giá trị giả, nên bỏ qua cột `t_user_s` và `rtf`.

### Phân tích hàm

```bash
bash scripts/callgraph_faac.sh input/wav48k/sqam_27_48k.wav 96
bash scripts/callgraph_fdk.sh input/wav48k/sqam_27_48k.wav 96 1
```

Tham số lần lượt là file WAV, bitrate (kbps) và, với FDK-AAC, afterburner (1 là bật, 0 là tắt). Kết quả gồm `top_functions.txt` (các hàm tốn nhiều lệnh nhất) và `callgraph.png` (sơ đồ gọi hàm).

## Các cấu hình khảo sát

Bitrate: 64, 80, 96, 112, 128 kbps, chế độ CBR.

| Cấu hình | Ý nghĩa | FAAC | FDK-AAC |
|---|---|---|---|
| `full` | Mặc định | ✓ | ✓ |
| `notns` | Tắt TNS (FDK-AAC tự tắt luôn PNS) | ✓ | ✓ |
| `nopns` | Tắt PNS | ✓ | ✓ |
| `ms` | Ép stereo M/S | ✓ | |
| `is` | Ép intensity stereo | ✓ | |
| `noms` | Tắt M/S | | ✓ |
| `nois` | Tắt intensity stereo | | ✓ |
| `lr` | Mã hóa riêng hai kênh L/R | ✓ | ✓ |
| `longonly` | Chỉ dùng khối dài | ✓ | ✓ |
| `shortonly` | Chỉ dùng khối ngắn | ✓ | |
| `bw16k` | Giới hạn băng thông 16 kHz | ✓ | |
| `noab` | Tắt afterburner | | ✓ |

FDK-AAC gốc không có tùy chọn bật/tắt các công cụ này. Patch trong `patches/` thêm các biến môi trường `FDK_USE_TNS`, `FDK_USE_PNS`, `FDK_USE_IS`, `FDK_USE_MS` và `FDK_LONG_ONLY`.

## Các cột trong file CSV

| Cột | Ý nghĩa |
|---|---|
| `cfg`, `rate`, `file` | Cấu hình, bitrate đặt (kbps), tên file WAV |
| `kbps` | Bitrate thực |
| `mse` | Sai số bình phương trung bình so với file gốc |
| `snr_db` | SNR trên cả file (dB) |
| `segsnr_db` | SNR trung bình theo từng đoạn 1024 mẫu (dB) |
| `t_user_s` | Thời gian mã hóa (giây), lấy lần nhanh nhất trong 3 lần |
| `rtf` | Thời gian mã hóa chia cho độ dài âm thanh |
| `delay_mau` | Độ trễ (số mẫu), đã được bù trước khi tính SNR |
| `mos_lqo` | Điểm chất lượng nghe của ViSQOL, càng cao càng tốt |
| `mem_kb` | Bộ nhớ đỉnh khi mã hóa (KB) |

`faac_time.csv` có các cột riêng: `cfg, rate, file, t_s, mem_kb, exit`. Cột `exit` phải bằng 0.

> Trong `faac_all.csv` hiện có, các cột `t_user_s`, `rtf`, `mem_kb` bị đo sai do bản script cũ thiếu cờ `--overwrite`. Hãy lấy thời gian và bộ nhớ của FAAC từ `faac_time.csv`.
