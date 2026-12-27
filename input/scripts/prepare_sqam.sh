#!/usr/bin/env bash
# Chuyen cac track EBU SQAM (FLAC/WAV 44,1 kHz) da chon sang WAV 48 kHz, stereo, 16-bit (nhom A cua bo input).
# Dung:  bash prepare_sqam.sh <thu_muc_ra> <file1> [file2 ...]
# Vi du: bash prepare_sqam.sh ../Input ~/sqam/27.flac ~/sqam/35.flac ...
# Bo resample: soxr neu FFmpeg co (chat luong cao), neu khong dung swr mac dinh. Ghi lai bo da dung vao prepare_sqam.log.
set -euo pipefail
OUT=${1:?thieu thu muc ra}; shift; mkdir -p "$OUT"
RS=""; ffmpeg -hide_banner -filters 2>/dev/null | grep -q " aresample" && \
  ffmpeg -hide_banner -h filter=aresample 2>/dev/null | grep -q soxr && ffmpeg -hide_banner -buildconf 2>/dev/null | grep -q libsoxr && RS=":resampler=soxr"
LOG="$OUT/prepare_sqam.log"; echo "# $(date) resampler=${RS:-swr}" >> "$LOG"
for f in "$@"; do
  n=$(basename "${f%.*}"); o="$OUT/sqam_${n}_48k.wav"
  ffmpeg -hide_banner -loglevel error -y -i "$f" -af "aresample=48000$RS" -ac 2 -c:a pcm_s16le "$o"
  echo "$f -> $o  ($(ffprobe -v error -show_entries stream=sample_rate,channels -of csv=p=0 "$o"), $(ffprobe -v error -show_entries format=duration -of csv=p=0 "$o") s)" | tee -a "$LOG"
done
