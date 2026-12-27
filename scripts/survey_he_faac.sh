#!/usr/bin/env bash
# =============================================================================
# survey_he_faac.sh - Khảo sát FAAC HE-AAC v1 trên 12 file WAV
#
#   he-v1 : 32 48 64 80 96 112 128 kbps  -> 7 x 12 = 84 dòng
#   lc    : 32 48 kbps                   -> 2 x 12 = 24 dòng
#           (LC 64..128 đã có trong faac_all.csv, cấu hình "full")
#   Tổng 108 dòng, khoảng 2 giờ (ViSQOL chiếm gần hết thời gian).
#
# Chạy:
#   cd ~/my_workspace/AAC
#   nohup bash scripts/survey_he_faac.sh > survey_he.log 2>&1 &
#   tail -f survey_he.log
#
# Kết quả: out/faac_he/faac_he.csv (cùng các cột với faac_all.csv)
# =============================================================================
cd ~/my_workspace/AAC || exit 1
export PATH=$PWD/install/bin:$PATH
export LD_LIBRARY_PATH=$PWD/install/lib:$PWD/install/lib64:$LD_LIBRARY_PATH

RA=out/faac_he
CSV=$RA/faac_he.csv
TAM=$RA/thoi_gian.txt
VISQOL=Ref_model/visqol
MODEL=$VISQOL/model/libsvm_nu_svr_model.txt
mkdir -p $RA

# HE-AAC trễ nhiều hơn LC, nên nới vùng dò trễ từ 4096 lên 8192 mẫu.
# Chỉ sửa trên bản sao, không đụng vào scripts/measure_all.py.
sed 's/:4096\]/:8192]/' scripts/measure_all.py > $RA/do_he.py
grep -q ':8192\]' $RA/do_he.py || { echo "LOI: khong sua duoc measure_all.py"; exit 1; }

echo "cfg,rate,file,kbps,mse,snr_db,segsnr_db,t_user_s,rtf,delay_mau,mos_lqo,mem_kb" > $CSV

chay() {   # chay <profile> <bitrate>
  for wav in input/wav48k/*.wav; do
    ten=$(basename $wav .wav)
    aac=$RA/${ten}_$1_$2.aac
    dec=$RA/${ten}_$1_$2.dec.wav

    # Mã hóa 3 lần, lấy lần nhanh nhất.
    # --rate keep: giữ 48 kHz (LC 32 kbps mặc định bị faac hạ xuống 32 kHz).
    t_min=999
    for lan in 1 2 3; do
      t0=$(date +%s%N)
      /usr/bin/time -f "%M" -o $TAM \
        faac --overwrite --profile $1 --rate keep -b $2 --cbr -o $aac $wav \
        > /dev/null 2>&1
      loi=$?
      t1=$(date +%s%N)
      t_min=$(awk -v a=$t0 -v b=$t1 -v m=$t_min \
              'BEGIN {t=(b-a)/1e9; printf "%.4f", (t < m) ? t : m}')
    done
    mem=$(tail -n 1 $TAM)
    if [ $loi -ne 0 ]; then echo "LOI faac: $1 $2 $ten"; continue; fi

    ffmpeg -v error -y -i $aac $dec
    fs=$(ffprobe -v error -show_entries stream=sample_rate -of csv=p=0 $dec)
    if [ "$fs" != 48000 ]; then echo "LOI giai ma: $1 $2 $ten, fs=$fs"; continue; fi

    so=$(python3 $RA/do_he.py $wav $dec $aac $t_min)
    mos=$($VISQOL/bazel-bin/visqol --reference_file $wav --degraded_file $dec \
          --similarity_to_quality_model $MODEL 2>/dev/null \
          | awk '/MOS-LQO/ {print $2}')
    echo "$1,$2,$ten,$so,$mos,$mem" >> $CSV
    rm -f $dec
  done
  echo "xong $1 $2 kbps"
}

for b in 32 48 64 80 96 112 128; do chay he-v1 $b; done
for b in 32 48;                  do chay lc    $b; done
rm -f $TAM
echo "HOAN THANH -> $CSV"
