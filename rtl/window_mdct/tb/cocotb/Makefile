# =============================================================================
# Makefile: kiểm thử mdct_core bằng cocotb 2.0.1 trên QuestaSim
# =============================================================================
#
# "make" đọc file này để biết phải biên dịch gì và chạy gì. Khi gõ "make":
#
#   1. Biên dịch mã nguồn FDK thành thư viện libfdk_mdct.so (kết quả chuẩn).
#   2. Questa biên dịch các file VHDL của mdct_core.
#   3. Questa chạy mô phỏng, cocotb điều khiển bằng test_mdct_core.py.
#   4. In bảng tổng kết PASS / FAIL.
#
# CÁC LỆNH HAY DÙNG (chạy trong thư mục chứa file này)
#
#   make golden                        chỉ làm bước 1 và kiểm tra thư viện FDK
#   make                               chạy tất cả các bài
#   make COCOTB_TEST_FILTER=mdct_01    chỉ chạy bài có tên chứa "mdct_01"
#   make COCOTB_RANDOM_SEED=1234       chạy lại với đúng dãy ngẫu nhiên cũ
#                                      (số seed được in ở đầu log)
#   make WAVES=1                       ghi thêm dạng sóng
#   make clean                         xóa kết quả biên dịch và mô phỏng cũ
#
# CẦN CÓ TRƯỚC KHI CHẠY
#
#   - Đã load module Questa (gõ "vsim -version" phải ra phiên bản).
#   - Đã bật môi trường Python: source ~/my_workspace/AAC/venv/bin/activate
#
# CÚ PHÁP CẦN BIẾT
#
#   A ?= x     gán A = x, trừ khi A đã được đặt ở dòng lệnh, ví dụ make A=y
#   A  = x     gán A = x
#   A := x     gán A = x và tính giá trị ngay lúc đó
#   A += x     nối thêm x vào A
#   $(A)       lấy giá trị của A
#   \          ở cuối dòng: còn tiếp ở dòng dưới
#   dich: nguon     muốn có "dich" thì cần "nguon"; các dòng lệnh bên dưới
#                   phải bắt đầu bằng phím TAB, không được dùng dấu cách


# -----------------------------------------------------------------------------
# 1. ĐƯỜNG DẪN: nếu thư mục của bạn khác thì sửa ở đây
# -----------------------------------------------------------------------------

# Thư mục mã nguồn FDK-AAC 3.0.0 đã giải nén (bên trong phải có thư mục cpp).
FDK ?= $(HOME)/my_workspace/AAC/Ref_model/fdk-aac-3.0.0

# Thư mục chứa các file .wav 16 bit, dùng cho bài mdct_07.
# "export" để chương trình Python cũng đọc được biến này.
WAV_DIR ?= $(HOME)/my_workspace/AAC/input/wav48k
export WAV_DIR

# Thư mục window_mdct, nằm trên thư mục này 2 cấp (tb/cocotb -> window_mdct).
# CURDIR là thư mục đang chạy make.
ROOT := $(abspath $(CURDIR)/../..)

# Hai thư mục chứa code VHDL.
FFT  := $(ROOT)/fft_radix2_core/rtl
MDCT := $(ROOT)/rtl


# -----------------------------------------------------------------------------
# 2. CẤU HÌNH COCOTB: tên các biến này do cocotb quy định, không đổi được
# -----------------------------------------------------------------------------

# Trình mô phỏng. "questa-compat" là chế độ cho Questa cũ hơn bản 2025.2.
SIM ?= questa-compat

# Ngôn ngữ của khối cần kiểm thử.
TOPLEVEL_LANG = vhdl

# Tên entity cần kiểm thử.
COCOTB_TOPLEVEL = mdct_core

# File Python chứa các bài kiểm thử, viết không có đuôi .py.
COCOTB_TEST_MODULES = test_mdct_core

# Tùy chọn cho lệnh vcom: dùng chuẩn VHDL-2008, in ít thông báo.
COMPILE_ARGS = -2008 -quiet


# -----------------------------------------------------------------------------
# 3. CÁC FILE VHDL
# -----------------------------------------------------------------------------
# Thứ tự rất quan trọng: file nào được dùng thì phải biên dịch trước.
# Vì vậy package đứng đầu, khối con ở giữa, khối trên cùng đứng cuối.

# Khối FFT 64/512 điểm.
VHDL_SOURCES = \
  $(FFT)/fft_radix2_pkg.vhd \
  $(FFT)/fft_radix2_addr_gen.vhd \
  $(FFT)/fft_radix2_butterfly.vhd \
  $(FFT)/fft_radix2_control.vhd \
  $(FFT)/fft_radix2_twiddle_rom.vhd \
  $(FFT)/fft_radix2_memory.vhd \
  $(FFT)/fft_radix2_core.vhd

# Khối MDCT: package, các ROM.
VHDL_SOURCES += \
  $(MDCT)/mdct_pkg.vhd \
  $(MDCT)/mdct_window_rom.vhd \
  $(MDCT)/mdct_rotation_rom.vhd

# Khối MDCT: các bộ nhớ.
VHDL_SOURCES += \
  $(MDCT)/mdct_pcm_memory.vhd \
  $(MDCT)/mdct_work_memory.vhd \
  $(MDCT)/mdct_fft_cache_memory.vhd \
  $(MDCT)/mdct_spectrum_memory.vhd

# Khối MDCT: điều khiển, các bước tính, rồi khối trên cùng.
VHDL_SOURCES += \
  $(MDCT)/mdct_control.vhd \
  $(MDCT)/mdct_window_fold.vhd \
  $(MDCT)/mdct_dct4_pre.vhd \
  $(MDCT)/mdct_dct4_post.vhd \
  $(MDCT)/mdct_core.vhd


# -----------------------------------------------------------------------------
# 4. NỐI VỚI COCOTB
# -----------------------------------------------------------------------------

# Thư viện kết quả chuẩn, được tạo ở mục 5.
GOLDEN := $(CURDIR)/libfdk_mdct.so

# Báo cho cocotb: phải có thư viện này rồi mới chạy mô phỏng.
CUSTOM_SIM_DEPS += $(GOLDEN)

# Nạp Makefile có sẵn của cocotb. Phần gọi vcom và vsim nằm trong đó, nên file
# này không cần viết lại. "cocotb-config --makefiles" in ra nơi chứa nó.
# Dòng này phải đứng sau mục 1 đến 3 và trước mục 5.
include $(shell cocotb-config --makefiles)/Makefile.sim


# -----------------------------------------------------------------------------
# 5. TẠO KẾT QUẢ CHUẨN TỪ MÃ NGUỒN FDK
# -----------------------------------------------------------------------------

# Chỉ lấy những file FDK mà hàm mdct_block() cần, không biên dịch cả bộ FDK.
# "addprefix" ghép đường dẫn vào trước từng tên file.
FDK_SRC = \
  $(addprefix $(FDK)/cpp/libFDK/src/, \
    mdct.cpp dct.cpp fft.cpp fft_rad2.cpp \
    fixpoint_math.cpp scale.cpp FDK_tools_rom.cpp) \
  $(FDK)/cpp/libSYS/src/genericStds.cpp

# Biên dịch fdk_golden.cpp cùng các file FDK thành một thư viện mà Python gọi
# được. Chỉ biên dịch lại khi có file nguồn mới hơn thư viện.
#
#   -O2                        tối ưu tốc độ
#   -fwrapv                    khi tràn số thì quay vòng, giống phần cứng
#   -shared -fPIC              tạo thư viện .so thay vì chương trình chạy
#   -fno-exceptions -fno-rtti  tắt hai tính năng C++ mà FDK không dùng
#   -Wl,-Bsymbolic             thư viện chỉ dùng hàm của chính nó, không lẫn
#                              với hàm trùng tên trong Questa
#   -I<thư mục>                nơi tìm các file .h
#   -o $@                      tên file tạo ra ($@ là phần trước dấu hai chấm)
#   $^                         tất cả file nguồn (phần sau dấu hai chấm)
$(GOLDEN): fdk_golden.cpp $(FDK_SRC)
	gcc -O2 -fwrapv -fPIC -shared -fno-exceptions -fno-rtti -Wl,-Bsymbolic \
	  -I$(FDK)/cpp/libFDK/include -I$(FDK)/cpp/libSYS/include \
	  -o $@ $^

# "make golden": tạo thư viện, rồi so nó với công thức MDCT trong chuẩn ISO.
# Đúng thì in "PASS: golden".
# .PHONY nghĩa là "golden" chỉ là tên lệnh, không phải tên một file.
.PHONY: golden
golden: $(GOLDEN)
	python3 fdk_golden.py
