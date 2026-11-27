#!/usr/bin/env bash
#
# Transcode media cho DaVinci Resolve bản FREE trên Linux (không hỗ trợ H.264/H.265).
#
# Tác giả: sonht7 — DevOps shell pattern
#
# Vì sao cần: Resolve Free/Linux không decode H.264/HEVC (video điện thoại, screen
# record...) → import vào bị "Media Offline". Cách chuẩn: chuyển nguồn sang DNxHR
# (codec biên tập, Resolve đọc tốt) để dựng; render xong chuyển ngược về H.264 để
# chia sẻ.
#
# CÁCH DÙNG:
#   bash 02_transcode_media.sh to-edit  <input> [output.mov]   # H.264/HEVC -> DNxHR (để dựng)
#   bash 02_transcode_media.sh to-h264  <input> [output.mp4]   # bản render -> H.264 (để chia sẻ)
#   bash 02_transcode_media.sh batch-edit <thư_mục>            # transcode cả thư mục sang DNxHR
#
# Yêu cầu: ffmpeg (script tự cài nếu thiếu).

set -euo pipefail

log()  { echo -e "\e[1;32m[+]\e[0m $*"; }
err()  { echo -e "\e[1;31m[x]\e[0m $*" >&2; }

ensure_ffmpeg() {
  if ! command -v ffmpeg >/dev/null; then
    log "Chưa có ffmpeg — đang cài..."
    sudo apt-get update -y && sudo apt-get install -y ffmpeg
  fi
}

# H.264/HEVC -> DNxHR HQ trong .mov, audio PCM 16-bit (Resolve Free đọc tốt).
to_edit() {
  local in="$1" out="${2:-${1%.*}_DNxHR.mov}"
  [[ -f "$in" ]] || { err "Không thấy file: $in"; exit 1; }
  log "Transcode để DỰNG: $in"
  log "  → $out  (DNxHR HQ + PCM)"
  ffmpeg -hide_banner -i "$in" \
    -c:v dnxhd -profile:v dnxhr_hq -pix_fmt yuv422p \
    -c:a pcm_s16le \
    "$out"
  log "Xong. Import '$out' vào Resolve."
}

# Bản render (DNxHR/ProRes/...) -> H.264 mp4 để chia sẻ (Resolve Free không xuất H.264).
to_h264() {
  local in="$1" out="${2:-${1%.*}_h264.mp4}"
  [[ -f "$in" ]] || { err "Không thấy file: $in"; exit 1; }
  log "Transcode để CHIA SẺ: $in"
  log "  → $out  (H.264 CRF18 + AAC)"
  ffmpeg -hide_banner -i "$in" \
    -c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p \
    -c:a aac -b:a 192k -movflags +faststart \
    "$out"
  log "Xong: $out"
}

batch_edit() {
  local dir="$1" f
  [[ -d "$dir" ]] || { err "Không thấy thư mục: $dir"; exit 1; }
  shopt -s nullglob nocaseglob
  for f in "$dir"/*.{mp4,mov,mkv,m4v,hevc,mts}; do
    to_edit "$f"
  done
  shopt -u nullglob nocaseglob
}

ensure_ffmpeg
case "${1:-}" in
  to-edit)    shift; to_edit "$@" ;;
  to-h264)    shift; to_h264 "$@" ;;
  batch-edit) shift; batch_edit "$@" ;;
  *)
    err "Lệnh không hợp lệ."
    echo "Dùng: $0 {to-edit|to-h264|batch-edit} <input> [output]"
    exit 1 ;;
esac
