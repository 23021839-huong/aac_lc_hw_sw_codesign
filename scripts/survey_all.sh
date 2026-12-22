#!/usr/bin/env bash
# =============================================================================
# survey_all.sh - Khảo sát tổng quát FAAC trên 12 file WAV
#
# Chạy: 9 cấu hình tool  x  5 bitrate (CBR)  x  12 file  = 540 lần mã hóa
#
# Với MỖI lần mã hóa, script:
#   1. Mã hóa WAV -> AAC bằng faac, chạy 3 lần, đo thời gian CPU + bộ nhớ đỉnh
#   2. Giải mã AAC -> WAV bằng ffmpeg
#   3. Gọi measure_all.py  -> kbps, MSE, SNR, segSNR, rtf, độ trễ
#   4. Gọi ViSQOL          -> MOS-LQO (chất lượng cảm nhận)
#   5. Ghi 1 dòng vào file CSV, xóa file WAV giải mã cho đỡ tốn dung lượng
#
# Cách chạy (chạy ngầm, thoát SSH vẫn tiếp tục):
#   cd ~/my_workspace/AAC
#   nohup bash scripts/survey_all.sh > survey_all.log 2>&1 &
#   tail -f survey_all.log        # xem tiến độ, Ctrl+C để thoát xem
#
# Kết quả:
#   out/faac/faac_all.csv  : bảng kết quả, 540 dòng
#   out/faac/all/*.aac     : các file AAC đã mã hóa (giữ lại để kiểm tra)
# =============================================================================


# -----------------------------------------------------------------------------
# Bước 0: thiết lập môi trường
#   Thêm thư mục install vào PATH và LD_LIBRARY_PATH để shell tìm được
#   faac, ffmpeg và thư viện libfaac.so (đã build ở bước trước).
# -----------------------------------------------------------------------------
cd ~/my_workspace/AAC
export PATH=$PWD/install/bin:$PATH
export LD_LIBRARY_PATH=$PWD/install/lib:$PWD/install/lib64:$LD_LIBRARY_PATH


# -----------------------------------------------------------------------------
# Bước 1: khai báo đường dẫn
# -----------------------------------------------------------------------------
THU_MUC_VAO=input/wav48k              # 12 file WAV gốc
THU_MUC_RA=out/faac/all               # nơi lưu file .aac
VISQOL=Ref_model/visqol               # thư mục ViSQOL đã build
MODEL_VISQOL=$VISQOL/model/libsvm_nu_svr_model.txt
FILE_CSV=out/faac/faac_all.csv        # bảng kết quả
FILE_TAM=out/faac/thoi_gian.txt       # file tạm chứa kết quả của /usr/bin/time
                                      # (không để ở /tmp: server dùng chung, dễ trùng tên với người khác)

mkdir -p $THU_MUC_RA

# Dòng tiêu đề CSV. Thứ tự cột phải khớp với dòng "echo" ở Bước 7.
#   cfg        : tên cấu hình tool
#   rate       : bitrate đặt (kbps)
#   file       : tên file WAV
#   kbps       : bitrate thực tế                          (hiệu quả nén)
#   mse        : sai số bình phương trung bình            (độ méo)
#   snr_db     : tỉ số tín hiệu / nhiễu (dB)              (độ méo)
#   segsnr_db  : SNR trung bình theo frame (dB)           (độ méo)
#   t_user_s   : thời gian mã hóa (s), lần nhanh nhất     (độ phức tạp)
#   rtf        : t_user_s / độ dài audio                  (độ phức tạp)
#   delay_mau  : số mẫu trễ của encoder
#   mos_lqo    : điểm ViSQOL, 1 đến 5                     (chất lượng cảm nhận)
#   mem_kb     : bộ nhớ đỉnh khi mã hóa (KB)              (độ phức tạp)
echo "cfg,rate,file,kbps,mse,snr_db,segsnr_db,t_user_s,rtf,delay_mau,mos_lqo,mem_kb" > $FILE_CSV


# -----------------------------------------------------------------------------
# Bước 2: danh sách cấu hình tool cần khảo sát
#   Mỗi phần tử có dạng  "tên:tùy chọn faac"
#   full      : mặc định, bật tất cả tool
#   notns     : tắt TNS
#   nopns     : tắt PNS
#   ms        : ép stereo M/S
#   is        : ép Intensity Stereo
#   lr        : ép stereo L/R (không ghép kênh)
#   longonly  : chỉ dùng block dài (tắt block switching)
#   shortonly : chỉ dùng block ngắn
#   bw16k     : giới hạn băng thông 16 kHz
# -----------------------------------------------------------------------------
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


# -----------------------------------------------------------------------------
# Vòng lặp chính: cấu hình -> bitrate -> file
# -----------------------------------------------------------------------------
for cau_hinh in "${DANH_SACH_CAU_HINH[@]}"; do
  ten_cfg=${cau_hinh%%:*}       # phần trước dấu ":"  (vd: notns)
  tuy_chon=${cau_hinh#*:}       # phần sau dấu ":"    (vd: --no-tns)

  for bitrate in $DANH_SACH_BITRATE; do
    for file_wav in $THU_MUC_VAO/*.wav; do

      ten=$(basename $file_wav .wav)                         # vd: sqam_27_48k
      file_aac=$THU_MUC_RA/${ten}_${ten_cfg}_${bitrate}.aac
      file_giai_ma=${file_aac%.aac}.dec.wav

      # -----------------------------------------------------------------
      # Bước 3: mã hóa + đo thời gian và bộ nhớ
      #   Thời gian: đo bằng đồng hồ nano giây (date +%s%N) quanh lệnh faac.
      #     (Không dùng %U của /usr/bin/time vì chỉ chính xác tới 0.01 s,
      #      faac chạy quá nhanh nên ra 0.00)
      #   Bộ nhớ đỉnh: /usr/bin/time -f "%M" (KB)
      #   Chạy 3 lần, lấy thời gian NHỎ NHẤT để giảm nhiễu do server bận.
      #   --cbr: bitrate cố định, để so sánh công bằng giữa các cấu hình.
      # -----------------------------------------------------------------
      t_nho_nhat=999
      bo_nho=0
      for lan in 1 2 3; do
        t0=$(date +%s%N)
        /usr/bin/time -f "%M" -o $FILE_TAM \
          faac --object-type lc -b $bitrate --cbr $tuy_chon -o $file_aac $file_wav \
          > /dev/null 2>&1
        t1=$(date +%s%N)
        # Lấy DÒNG CUỐI: nếu faac trả mã lỗi khác 0, /usr/bin/time chèn thêm
        # dòng "Command exited with non-zero status ..." ở đầu file.
        bo_nho=$(tail -n 1 $FILE_TAM)
        # Đổi ns -> giây và lấy giá trị nhỏ hơn (tính bằng awk)
        t_nho_nhat=$(awk -v t0="$t0" -v t1="$t1" -v b="$t_nho_nhat" \
                     'BEGIN {a=(t1-t0)/1e9; printf "%.4f", (a < b) ? a : b}')
      done

      # -----------------------------------------------------------------
      # Bước 4: giải mã AAC -> WAV bằng ffmpeg
      # -----------------------------------------------------------------
      ffmpeg -v error -y -i $file_aac $file_giai_ma

      # -----------------------------------------------------------------
      # Bước 5: chỉ số khách quan (measure_all.py)
      #   In ra: kbps,mse,snr_db,segsnr_db,t_user_s,rtf,delay_mau
      # -----------------------------------------------------------------
      chi_so=$(python3 scripts/measure_all.py $file_wav $file_giai_ma $file_aac $t_nho_nhat)

      # -----------------------------------------------------------------
      # Bước 6: chất lượng cảm nhận (ViSQOL)
      #   Lấy số đứng sau chữ "MOS-LQO:" trong kết quả in ra.
      # -----------------------------------------------------------------
      mos=$($VISQOL/bazel-bin/visqol \
              --reference_file $file_wav \
              --degraded_file $file_giai_ma \
              --similarity_to_quality_model $MODEL_VISQOL 2>/dev/null \
            | awk '/MOS-LQO/ {print $2}')

      # -----------------------------------------------------------------
      # Bước 7: ghi 1 dòng vào CSV, xóa file WAV giải mã
      # -----------------------------------------------------------------
      echo "$ten_cfg,$bitrate,$ten,$chi_so,$mos,$bo_nho" >> $FILE_CSV
      rm -f $file_giai_ma

    done
    echo "xong $ten_cfg $bitrate kbps"     # báo tiến độ ra log
  done
done

echo "HOAN THANH -> $FILE_CSV"
