#!/usr/bin/env bash
# =============================================================================
# do_thoi_gian_faac.sh - Đo lại THỜI GIAN và BỘ NHỚ mã hóa của FAAC
#
# Vì sao cần: survey_all.sh bản cũ thiếu cờ --overwrite, faac 3.x từ chối ghi
# đè file .aac đã có và thoát ngay (~4 ms), nên 2 cột t_user_s và mem_kb trong
# faac_all.csv là của lần chạy LỖI. Các cột chất lượng (kbps, MSE, SNR,
# segSNR, MOS-LQO) vẫn đúng. Script này chỉ đo lại 2 cột sai, không gọi
# ffmpeg/ViSQOL nên chạy nhanh (vài phút).
#
# Chạy:
#   cd ~/my_workspace/AAC
#   bash scripts/do_thoi_gian_faac.sh
#
# Kết quả: out/faac/faac_time.csv
#   cfg,rate,file,t_s,mem_kb,exit
#   t_s    : thời gian mã hóa nhỏ nhất trong 3 lần (giây, đồng hồ thực)
#   mem_kb : bộ nhớ đỉnh (KB), đo bằng /usr/bin/time -f "%M"
#   exit   : mã thoát của faac, phải = 0 (khác 0 là dòng đó hỏng)
# =============================================================================
cd ~/my_workspace/AAC
export PATH=$PWD/install/bin:$PATH
export LD_LIBRARY_PATH=$PWD/install/lib:$PWD/install/lib64:$LD_LIBRARY_PATH

THU_MUC_VAO=input/wav48k
FILE_AAC=out/faac/tam_do_thoi_gian.aac     # file ra tạm, ghi đè mỗi lần
FILE_TAM=out/faac/thoi_gian.txt
FILE_CSV=out/faac/faac_time.csv

# Giống hệt danh sách trong survey_all.sh
DANH_SACH_CAU_HINH=(
  "full:"
  "notns:--no-tns"
  "nopns:--no-pns"
  "ms:--stereo-mode ms"
  "is:--stereo-mode is"
  "lr:--stereo-mode lr"
  "longonly:--block-type noshort"
  "shortonly:--block-type nolong"
  "bw16k:-c 16000"
)
DANH_SACH_BITRATE="64 80 96 112 128"

echo "cfg,rate,file,t_s,mem_kb,exit" > $FILE_CSV

for cau_hinh in "${DANH_SACH_CAU_HINH[@]}"; do
  ten_cfg=${cau_hinh%%:*}
  tuy_chon=${cau_hinh#*:}
  for bitrate in $DANH_SACH_BITRATE; do
    for file_wav in $THU_MUC_VAO/*.wav; do
      ten=$(basename $file_wav .wav)
      t_nho_nhat=999
      for lan in 1 2 3; do
        t0=$(date +%s%N)
        /usr/bin/time -f "%M" -o $FILE_TAM \
          faac --overwrite --object-type lc -b $bitrate --cbr $tuy_chon \
               -o $FILE_AAC $file_wav > /dev/null 2>&1
        ma_thoat=$?
        t1=$(date +%s%N)
        bo_nho=$(tail -n 1 $FILE_TAM)
        t_nho_nhat=$(awk -v t0="$t0" -v t1="$t1" -v b="$t_nho_nhat" \
                     'BEGIN {a=(t1-t0)/1e9; printf "%.4f", (a < b) ? a : b}')
      done
      echo "$ten_cfg,$bitrate,$ten,$t_nho_nhat,$bo_nho,$ma_thoat" >> $FILE_CSV
    done
    echo "xong $ten_cfg $bitrate kbps"
  done
done
rm -f $FILE_AAC
echo "HOAN THANH -> $FILE_CSV"
