#!/usr/bin/env bash
# =============================================================================
# callgraph_faac.sh - Vẽ đồ thị lời gọi hàm của FAAC và đo % thời gian từng hàm
#
# Cách dùng:
#   cd ~/my_workspace/AAC
#   bash scripts/callgraph_faac.sh input/wav48k/sqam_27_48k.wav 96
#        (tham số 1: file WAV, tham số 2: bitrate kbps; mặc định 96)
#
# Kết quả (trong out/faac/callgraph/):
#   cg.out           : dữ liệu thô của callgrind
#   top_functions.txt: bảng các hàm tốn nhiều lệnh nhất (% so với tổng)
#   callgraph.png    : sơ đồ lời gọi hàm, mỗi khối có % thời gian
#
# Yêu cầu: valgrind (có sẵn trên server), graphviz (lệnh dot),
#          gprof2dot (cài 1 lần: pip install --user gprof2dot)
# =============================================================================

# Bước 0: môi trường. Ưu tiên bản build "prof" (có thông tin debug -g) để
# callgrind hiện được tên hàm và dòng lệnh; nếu không có thì dùng bản release.
cd ~/my_workspace/AAC
if [ -x install-prof/bin/faac ]; then GOC=$PWD/install-prof; else GOC=$PWD/install; fi
export PATH=$GOC/bin:$HOME/.local/bin:$PATH
export LD_LIBRARY_PATH=$GOC/lib:$GOC/lib64:$LD_LIBRARY_PATH
echo "Dung faac trong: $GOC"

# Bước 1: tham số
FILE_WAV=${1:-input/wav48k/sqam_27_48k.wav}
BITRATE=${2:-96}
RA=out/faac/callgraph
mkdir -p $RA

# Bước 2: chạy faac dưới callgrind
#   callgrind đếm số lệnh máy (instruction) của từng hàm -> không bị ảnh hưởng
#   bởi việc server bận; chậm hơn chạy thường khoảng 50 lần.
valgrind --tool=callgrind --callgrind-out-file=$RA/cg.out \
  faac --object-type lc -b $BITRATE --cbr --overwrite -o $RA/x.aac $FILE_WAV

# Bước 3: bảng các hàm tốn nhiều lệnh nhất
#   --inclusive=yes: tính cả các hàm con được gọi bên trong
callgrind_annotate --inclusive=yes $RA/cg.out | head -60 > $RA/top_functions.txt
echo "=== 30 dong dau cua bang (inclusive) ==="
head -30 $RA/top_functions.txt

# Bước 4: vẽ đồ thị lời gọi hàm
#   -n 1 : bỏ các hàm chiếm < 1% để hình gọn
#   -e 1 : bỏ các mũi tên < 1%
if command -v gprof2dot >/dev/null && command -v dot >/dev/null; then
  gprof2dot -f callgrind -n 1 -e 1 $RA/cg.out | dot -Tpng -o $RA/callgraph.png
  echo "Da ve: $RA/callgraph.png  (chep ve may bang WinSCP de xem)"
else
  echo "Thieu gprof2dot hoac dot: pip install --user gprof2dot ; graphviz can 'module load graphviz'"
fi
