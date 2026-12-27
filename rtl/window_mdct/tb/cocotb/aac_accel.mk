# =============================================================================
# aac_accel.mk: kiểm thử IP aac_accel bằng cocotb 2.0.1 trên QuestaSim
# =============================================================================
#
# File này giống Makefile của mdct_core, chỉ khác khối cần kiểm thử, file bài
# kiểm thử và nơi ghi kết quả. Phải để nó trong cùng thư mục với Makefile đó, vì
# dùng chung test_mdct_core.py, fdk_golden.py và thư viện libfdk_mdct.so.
#
# CÁC LỆNH HAY DÙNG ("-f aac_accel.mk" bảo make đọc file này thay cho Makefile)
#
#   make -f aac_accel.mk                              chạy tất cả các bài
#   make -f aac_accel.mk COCOTB_TEST_FILTER=ip_02     chỉ chạy bài ip_02
#   make -f aac_accel.mk COCOTB_RANDOM_SEED=1234      chạy lại đúng dãy ngẫu
#                                                     nhiên cũ
#   make -f aac_accel.mk IP_FRAMES=1000               bài ip_07 chạy 1000 frame
#   make -f aac_accel.mk clean                        xóa kết quả cũ
#
# Không chạy cùng lúc với "make" của mdct_core trong cùng thư mục, vì cả hai
# dùng chung file modelsim.ini.

# -----------------------------------------------------------------------------
# 1. ĐƯỜNG DẪN
# -----------------------------------------------------------------------------

# Thư mục mã nguồn FDK-AAC 3.0.0 (bên trong phải có thư mục cpp).
FDK ?= $(HOME)/my_workspace/AAC/Ref_model/fdk-aac-3.0.0

# Thư mục window_mdct, nằm trên thư mục này 2 cấp.
ROOT := $(abspath $(CURDIR)/../..)
FFT  := $(ROOT)/fft_radix2_core/rtl
RTL  := $(ROOT)/rtl

# -----------------------------------------------------------------------------
# 2. CẤU HÌNH COCOTB
# -----------------------------------------------------------------------------

SIM ?= questa-compat
TOPLEVEL_LANG = vhdl

# Khối cần kiểm thử và file Python chứa các bài.
COCOTB_TOPLEVEL = aac_accel
COCOTB_TEST_MODULES = test_aac_accel

COMPILE_ARGS = -2008 -quiet

# Nơi ghi kết quả, để riêng nên không ghi đè kết quả của mdct_core.
SIM_BUILD = sim_build_aac_accel
COCOTB_RESULTS_FILE = results_aac_accel.xml

# Số frame của bài ip_07. "export" để chương trình Python đọc được.
IP_FRAMES ?= 100
export IP_FRAMES

# -----------------------------------------------------------------------------
# 3. CÁC FILE VHDL: file nào được dùng thì phải đứng trước
# -----------------------------------------------------------------------------

# "addprefix" ghép đường dẫn vào trước từng tên file.
VHDL_SOURCES = \
  $(addprefix $(FFT)/, \
    fft_radix2_pkg.vhd fft_radix2_addr_gen.vhd fft_radix2_butterfly.vhd \
    fft_radix2_control.vhd fft_radix2_twiddle_rom.vhd fft_radix2_memory.vhd \
    fft_radix2_core.vhd) \
  $(addprefix $(RTL)/, \
    mdct_pkg.vhd mdct_window_rom.vhd mdct_rotation_rom.vhd \
    mdct_pcm_memory.vhd mdct_work_memory.vhd mdct_fft_cache_memory.vhd \
    mdct_spectrum_memory.vhd mdct_control.vhd mdct_window_fold.vhd \
    mdct_dct4_pre.vhd mdct_dct4_post.vhd mdct_core.vhd \
    aac_accel.vhd)

# -----------------------------------------------------------------------------
# 4. NỐI VỚI COCOTB VÀ TẠO KẾT QUẢ CHUẨN TỪ FDK (giống Makefile)
# -----------------------------------------------------------------------------

GOLDEN := $(CURDIR)/libfdk_mdct.so
CUSTOM_SIM_DEPS += $(GOLDEN)

include $(shell cocotb-config --makefiles)/Makefile.sim

FDK_SRC = \
  $(addprefix $(FDK)/cpp/libFDK/src/, \
    mdct.cpp dct.cpp fft.cpp fft_rad2.cpp \
    fixpoint_math.cpp scale.cpp FDK_tools_rom.cpp) \
  $(FDK)/cpp/libSYS/src/genericStds.cpp

$(GOLDEN): fdk_golden.cpp $(FDK_SRC)
	gcc -O2 -fwrapv -fPIC -shared -fno-exceptions -fno-rtti -Wl,-Bsymbolic \
	  -I$(FDK)/cpp/libFDK/include -I$(FDK)/cpp/libSYS/include \
	  -o $@ $^
