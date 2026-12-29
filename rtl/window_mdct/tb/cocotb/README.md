# Kiểm thử bằng cocotb

Thư mục này kiểm thử hai khối phần cứng bằng Python (cocotb) trên QuestaSim:

- `mdct_core`: khối cửa sổ + MDCT.
- `aac_accel`: IP có giao tiếp AXI, bên trong dùng `mdct_core`.

Kết quả của phần cứng được so **từng bit** với hàm `mdct_block()` của FDK-AAC 3.0.0, không cho phép sai lệch nào.

## Cách hoạt động

```
              ┌──> mdct_core / aac_accel (VHDL, chạy trên Questa) ──┐
Dữ liệu PCM ──┤                                                     ├──> so từng bit
              └──> mdct_block() của FDK-AAC (C++, gọi từ Python) ───┘
```

1. `make` biên dịch phần MDCT của FDK-AAC thành thư viện `libfdk_mdct.so`. Đây là kết quả chuẩn.
2. Questa biên dịch các file VHDL và chạy mô phỏng.
3. Bài test viết bằng Python tạo dữ liệu, điều khiển tín hiệu, đọc kết quả và so với kết quả chuẩn.

Bản thân kết quả chuẩn cũng được kiểm tra bằng công thức MDCT trong chuẩn ISO (`make golden`).

## Các file

| File | Chức năng |
|---|---|
| `Makefile` | Biên dịch và chạy kiểm thử `mdct_core` |
| `aac_accel.mk` | Biên dịch và chạy kiểm thử `aac_accel` |
| `test_mdct_core.py` | 11 bài kiểm thử của `mdct_core` |
| `test_aac_accel.py` | 9 bài kiểm thử của `aac_accel`. Python đóng vai PS (AXI4-Lite) và DMA (AXI4-Stream) |
| `fdk_golden.cpp` | Lớp C mỏng để gọi `mdct_block()` của FDK-AAC |
| `fdk_golden.py` | Gọi thư viện FDK-AAC từ Python và tự kiểm tra theo công thức ISO |

Các file sinh ra khi chạy không được lưu trong repo: `libfdk_mdct.so`, `sim_build*/`, `results*.xml`, `__pycache__/`.

## Chuẩn bị

- QuestaSim. Các kết quả bên dưới chạy trên bản 2024.2.
- Python 3 và cocotb 2.0.1: `pip install cocotb==2.0.1`
- `gcc` để biên dịch FDK-AAC.
- Mã nguồn FDK-AAC 3.0.0 ở `~/my_workspace/AAC/Ref_model/fdk-aac-3.0.0`. Mã nguồn này không nằm trong repo, tải tại [mstorsjo/fdk-aac](https://github.com/mstorsjo/fdk-aac).
- 12 file WAV trong `~/my_workspace/AAC/input/wav48k`, dùng cho bài `mdct_07`.

Nếu thư mục của bạn khác, thêm `FDK=<đường dẫn>` hoặc `WAV_DIR=<đường dẫn>` vào sau lệnh `make`.

## Cách chạy

Nạp module Questa trước, rồi:

```bash
source ~/my_workspace/AAC/venv/bin/activate
cd ~/my_workspace/AAC/rtl/window_mdct/tb/cocotb
```

| Mục đích | Lệnh |
|---|---|
| Kiểm tra kết quả chuẩn, phải in `PASS: golden` | `make golden` |
| Chạy tất cả bài của `mdct_core` | `make` |
| Chạy một bài | `make COCOTB_TEST_FILTER=mdct_01` |
| Ghi dạng sóng | `make WAVES=1` |
| Chạy tất cả bài của `aac_accel` | `make -f aac_accel.mk` |
| Chạy một bài | `make -f aac_accel.mk COCOTB_TEST_FILTER=ip_02` |
| Đổi số frame của bài `ip_07` | `make -f aac_accel.mk IP_FRAMES=1000` |
| Xóa kết quả cũ | `make clean` hoặc `make -f aac_accel.mk clean` |

Dữ liệu thử có phần ngẫu nhiên. Khi có bài bị lỗi, lấy số seed ở đầu log và thêm `COCOTB_RANDOM_SEED=<số>` để chạy lại đúng trường hợp đó.

Không chạy hai bộ kiểm thử cùng lúc trong thư mục này, vì chúng dùng chung file `modelsim.ini`.

## Các bài kiểm thử

### `mdct_core`

| Bài | Nội dung |
|---|---|
| `mdct_01` | Một frame LONG, sóng sin 1 kHz |
| `mdct_03` | Mọi cách chuyển hợp lệ giữa các kiểu khối và dạng cửa sổ, trên cả hai kênh |
| `mdct_04` | Kênh L và R chạy xen kẽ ngẫu nhiên, lịch sử cửa sổ không được lẫn nhau |
| `mdct_05` | Tín hiệu biên: im lặng, biên độ lớn nhất, 1 LSB, xung |
| `mdct_06a` | Nạp PCM ngắt quãng, đọc phổ theo thứ tự ngẫu nhiên |
| `mdct_06b` | Đầu vào thay đổi trong lúc khối đang bận |
| `mdct_06c` | Reset ở mọi bước xử lý |
| `mdct_06d` | `clear_history` chỉ xóa lịch sử của kênh được chọn |
| `mdct_06e` | Đọc phổ của frame cũ trong lúc nạp frame mới |
| `mdct_07` | Âm thanh thật lấy từ các file WAV |
| `mdct_08` | Chạy dài với mọi thứ ngẫu nhiên cùng lúc |

### `aac_accel`

| Bài | Nội dung |
|---|---|
| `ip_01` | Đọc, ghi các thanh ghi qua AXI4-Lite |
| `ip_02` | Một frame stereo, L và R là hai sóng sin khác nhau |
| `ip_04` | AXI4-Stream bị ngắt quãng ngẫu nhiên |
| `ip_05` | Gói PCM thiếu hoặc thừa: có cờ lỗi, IP không treo |
| `ip_06a` | Ghi thanh ghi trong lúc IP đang bận |
| `ip_06b` | Reset cứng và reset mềm ở mọi bước |
| `ip_06c` | Xóa lịch sử cửa sổ của cả hai kênh |
| `ip_07` | Nhiều frame stereo liên tiếp (mặc định 100), mọi thứ ngẫu nhiên |
| `ip_08` | Tín hiệu ngắt |

Số bài lấy theo kế hoạch kiểm thử, nên có số bị bỏ qua.

## Kết quả

Chạy ngày 24/12/2026 trên QuestaSim 2024.2:

| Bộ kiểm thử | Kết quả | Thời gian chạy |
|---|---|---|
| `mdct_core` | Đạt 11/11 bài, khớp từng bit với FDK-AAC | Khoảng 26 phút |
| `aac_accel` | Đạt 9/9 bài, khớp từng bit với FDK-AAC | Khoảng 9 phút |
