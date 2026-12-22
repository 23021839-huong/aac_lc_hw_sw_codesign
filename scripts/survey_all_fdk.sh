#!/usr/bin/env bash
# =============================================================================
# survey_all_fdk.sh - Khảo sát tổng quát FDK-AAC (aac-enc) trên 12 file WAV
#
# Giống hệt survey_all.sh của FAAC, chỉ khác lệnh mã hóa và danh sách cấu hình.
#   8 cấu hình tool  x  5 bitrate (CBR)  x  12 file  = 480 lần mã hóa
#
# Bật/tắt tool: FDK không có tùy chọn dòng lệnh cho TNS/PNS/IS/MS, nên dùng
# BIẾN MÔI TRƯỜNG do patch fdk-aac-3.0.0_tools_env.patch thêm vào:
#   FDK_USE_TNS / FDK_USE_PNS / FDK_USE_IS / FDK_USE_MS = 0 để tắt
#   FDK_LONG_ONLY = 1 để chỉ dùng block dài
#   (không đặt biến nào -> giống hệt bản FDK gốc)
#
# Cách chạy:
#   cd ~/my_workspace/AAC
#   nohup bash scripts/survey_all_fdk.sh > survey_fdk.log 2>&1 &          # tất cả cấu hình
#   nohup bash scripts/survey_all_fdk.sh full notns > survey_fdk_1.log 2>&1 &   # chỉ vài cấu hình
#   -> Có thể mở nhiều lệnh song song, mỗi lệnh vài cấu hình, cho nhanh hơn
#      (mỗi cấu hình ghi CSV riêng nên không đè lên nhau).
#
# Kết quả:
#   out/fdk/fdk_<cfg>.csv : bảng kết quả của từng cấu hình (60 dòng/cấu hình)
#   Gộp lại sau khi chạy xong hết (1 dòng tiêu đề + dữ liệu của mọi cấu hình):
#     awk 'FNR>1 || NR==1' out/fdk/fdk_*.csv > out/fdk/fdk_all.csv
# =============================================================================

# -----------------------------------------------------------------------------
# Bước 0: môi trường
# -----------------------------------------------------------------------------
cd ~/my_workspace/AAC
export PATH=$PWD/install/bin:$PATH
export LD_LIBRARY_PATH=$PWD/install/lib:$PWD/install/lib64:$LD_LIBRARY_PATH

# -----------------------------------------------------------------------------
# Bước 1: đường dẫn
# -----------------------------------------------------------------------------
THU_MUC_VAO=input/wav48k
THU_MUC_RA=out/fdk/all
VISQOL=Ref_model/visqol
MODEL_VISQOL=$VISQOL/model/libsvm_nu_svr_model.txt
mkdir -p $THU_MUC_RA

# -----------------------------------------------------------------------------
# Bước 2: danh sách cấu hình  "tên:biến môi trường:afterburner"
#   full     : mặc định, bật tất cả tool, afterburner bật
#   notns    : tắt TNS   (LƯU Ý: FDK tự tắt luôn PNS khi TNS tắt, aacenc_lib.cpp)
#   nopns    : tắt PNS
#   nois     : tắt Intensity Stereo
#   noms     : tắt M/S
#   lr       : tắt cả M/S và IS (stereo L/R thuần)
#   longonly : chỉ dùng block dài (tắt block switching)
#   noab     : tắt afterburner (vòng lặp tối ưu thêm của FDK, -a 0)
# -----------------------------------------------------------------------------
TAT_CA=(
  "full::1"
  "notns:FDK_USE_TNS=0:1"
  "nopns:FDK_USE_PNS=0:1"
  "nois:FDK_USE_IS=0:1"
  "noms:FDK_USE_MS=0:1"
  "lr:FDK_USE_MS=0 FDK_USE_IS=0:1"
  "longonly:FDK_LONG_ONLY=1:1"
  "noab::0"
)
DANH_SACH_BITRATE="64 80 96 112 128"

# Nếu có tham số dòng lệnh thì chỉ chạy các cấu hình được nêu tên
if [ $# -gt 0 ]; then CHON=" $* "; else CHON=""; fi

for cau_hinh in "${TAT_CA[@]}"; do
  ten_cfg=${cau_hinh%%:*}                  # vd: lr
  phan_con=${cau_hinh#*:}
  bien_mt=${phan_con%:*}                   # vd: FDK_USE_MS=0 FDK_USE_IS=0
  ab=${phan_con##*:}                       # afterburner 0/1
  if [ -n "$CHON" ] && [[ "$CHON" != *" $ten_cfg "* ]]; then continue; fi

  FILE_CSV=out/fdk/fdk_${ten_cfg}.csv
  FILE_TAM=out/fdk/thoi_gian_${ten_cfg}.txt
  echo "cfg,rate,file,kbps,mse,snr_db,segsnr_db,t_user_s,rtf,delay_mau,mos_lqo,mem_kb" > $FILE_CSV

  for bitrate in $DANH_SACH_BITRATE; do
    for file_wav in $THU_MUC_VAO/*.wav; do
      ten=$(basename $file_wav .wav)
      file_aac=$THU_MUC_RA/${ten}_${ten_cfg}_${bitrate}.aac
      file_giai_ma=${file_aac%.aac}.dec.wav

      # ---------------------------------------------------------------
      # Bước 3: mã hóa + đo thời gian (date +%s%N) và bộ nhớ (%M)
      #   aac-enc: -t 2 = AAC-LC, -r = bitrate (bps), -a = afterburner,
      #            mặc định CBR, xuất ADTS, tự ghi đè file ra.
      #   "env $bien_mt" đặt biến môi trường CHỈ cho lệnh aac-enc này.
      #   Chạy 3 lần, lấy thời gian nhỏ nhất.
      # ---------------------------------------------------------------
      t_nho_nhat=999
      bo_nho=0
      for lan in 1 2 3; do
        rm -f $file_aac
        t0=$(date +%s%N)
        /usr/bin/time -f "%M" -o $FILE_TAM \
          env $bien_mt aac-enc -t 2 -r ${bitrate}000 -a $ab $file_wav $file_aac \
          > /dev/null 2>&1
        ma_thoat=$?
        t1=$(date +%s%N)
        bo_nho=$(tail -n 1 $FILE_TAM)
        t_nho_nhat=$(awk -v t0="$t0" -v t1="$t1" -v b="$t_nho_nhat" \
                     'BEGIN {a=(t1-t0)/1e9; printf "%.4f", (a < b) ? a : b}')
      done
      if [ $ma_thoat -ne 0 ] || [ ! -s $file_aac ]; then
        echo "LOI: aac-enc that bai ($ten_cfg $bitrate $ten), exit=$ma_thoat"
        continue
      fi

      # Bước 4: giải mã AAC -> WAV bằng ffmpeg
      ffmpeg -v error -y -i $file_aac $file_giai_ma

      # Bước 5: chỉ số khách quan
      chi_so=$(python3 scripts/measure_all.py $file_wav $file_giai_ma $file_aac $t_nho_nhat)

      # Bước 6: ViSQOL
      mos=$($VISQOL/bazel-bin/visqol \
              --reference_file $file_wav \
              --degraded_file $file_giai_ma \
              --similarity_to_quality_model $MODEL_VISQOL 2>/dev/null \
            | awk '/MOS-LQO/ {print $2}')

      # Bước 7: ghi CSV, xóa WAV giải mã
      echo "$ten_cfg,$bitrate,$ten,$chi_so,$mos,$bo_nho" >> $FILE_CSV
      rm -f $file_giai_ma
    done
    echo "xong $ten_cfg $bitrate kbps"
  done
  rm -f $FILE_TAM
done
echo "HOAN THANH"
