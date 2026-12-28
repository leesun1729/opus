#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/dist/opus-launch.mp4"
OUT="$ROOT/docs/media"
TMP="$ROOT/promo/work/gif_tmp"
mkdir -p "$OUT" "$TMP"

# 1) demo-launch.gif (~7.2s highlight montage) — target < 5.5 MB
LAUNCH_FILTER="[0:v]trim=start=0.5:end=1.7,setpts=PTS-STARTPTS[a];\
[0:v]trim=start=4.4:end=5.7,setpts=PTS-STARTPTS[b];\
[0:v]trim=start=8.8:end=10.1,setpts=PTS-STARTPTS[c];\
[0:v]trim=start=12.9:end=14.2,setpts=PTS-STARTPTS[d];\
[0:v]trim=start=17.0:end=18.3,setpts=PTS-STARTPTS[e];\
[0:v]trim=start=24.3:end=25.2,setpts=PTS-STARTPTS[f];\
[a][b][c][d][e][f]concat=n=6:v=1:a=0,fps=10,scale=600:-1:flags=lanczos[cat]"

ffmpeg -y -hide_banner -loglevel error -i "$SRC" \
  -filter_complex "${LAUNCH_FILTER};[cat]palettegen=max_colors=64:stats_mode=diff[p]" \
  -map "[p]" "$TMP/launch_pal.png"

ffmpeg -y -hide_banner -loglevel error -i "$SRC" -i "$TMP/launch_pal.png" \
  -filter_complex "${LAUNCH_FILTER};[cat][1:v]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
  "$OUT/demo-launch.gif"

# 2) demo-lyrics-vinyl.gif (~4.6s AMLL lyrics -> Vinyl beat ripples) — target < 3.5 MB
LV_FILTER="[0:v]trim=start=10.9:end=15.5,setpts=PTS-STARTPTS,fps=10,scale=560:-1:flags=lanczos[lv]"

ffmpeg -y -hide_banner -loglevel error -i "$SRC" \
  -filter_complex "${LV_FILTER};[lv]palettegen=max_colors=64:stats_mode=diff[p]" \
  -map "[p]" "$TMP/lv_pal.png"

ffmpeg -y -hide_banner -loglevel error -i "$SRC" -i "$TMP/lv_pal.png" \
  -filter_complex "${LV_FILTER};[lv][1:v]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
  "$OUT/demo-lyrics-vinyl.gif"

ls -lh "$OUT/demo-launch.gif" "$OUT/demo-lyrics-vinyl.gif"
