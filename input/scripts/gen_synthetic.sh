#!/usr/bin/env bash
# Tao 4 tin hieu tong hop 48 kHz, stereo, 16-bit, 10 s (nhom B cua bo input).
# Dung:  bash gen_synthetic.sh <thu_muc_ra>
set -euo pipefail
OUT=${1:?thieu thu muc ra}; mkdir -p "$OUT"; D=10; FS=48000
F="ffmpeg -hide_banner -loglevel error -y"
# B1: sine 1 kHz, bien do 0,5 (-6 dBFS), 2 kenh giong nhau (kiem tra MDCT, M/S)
$F -f lavfi -i "sine=f=1000:sample_rate=$FS:d=$D" -af "volume=4" -ac 2 -c:a pcm_s16le "$OUT/syn_sine1k.wav"
# B2: sweep log 20 Hz -> 20 kHz (kiem tra bang thong / tan so cat)
$F -f lavfi -i "aevalsrc='0.5*sin(2*PI*20*$D/log(1000)*(exp(t*log(1000)/$D)-1))':s=$FS:d=$D" -ac 2 -c:a pcm_s16le "$OUT/syn_sweep.wav"
# B3: nhieu hong, 2 kenh doc lap (kiem tra PNS, stereo khong tuong quan)
$F -f lavfi -i "anoisesrc=c=pink:r=$FS:a=0.25:d=$D:seed=1" -f lavfi -i "anoisesrc=c=pink:r=$FS:a=0.25:d=$D:seed=2" \
   -filter_complex "[0][1]amerge=inputs=2" -c:a pcm_s16le "$OUT/syn_pink.wav"
# B4: xung (burst 3 kHz dai 2 ms) moi 0,5 s xen im lang (kiem tra block switching, TNS, pre-echo)
$F -f lavfi -i "aevalsrc='if(lt(mod(t,0.5),0.002),0.8*sin(2*PI*3000*t),0)':s=$FS:d=$D" -ac 2 -c:a pcm_s16le "$OUT/syn_clicks.wav"
for f in "$OUT"/syn_*.wav; do echo "$f: $(ffprobe -v error -show_entries stream=sample_rate,channels,codec_name -of csv=p=0 "$f")"; done
