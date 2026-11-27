#!/usr/bin/env bash
#
# Cài DaVinci Resolve (Free hoặc Studio) trên Ubuntu 24.04/26.04 với GPU AMD.
#
# Tác giả: sonht7 — DevOps shell pattern
# Môi trường đích đã kiểm chứng: Ubuntu 26.04, kernel 7.0, AMD RX 580 (Polaris),
#                                Mesa 26 (Rusticl), session Wayland.
#
# Vì sao script này tồn tại (3 cái "khó tính" của DaVinci trên Linux):
#   1) BMD chỉ hỗ trợ chính thức RHEL/CentOS → trên Ubuntu phải tự cài thư viện
#      phụ thuộc và "vô hiệu hoá" mấy lib glib mà Resolve đóng gói kèm (nếu để
#      nguyên sẽ xung đột với glib hệ thống → Resolve crash / không mở được).
#   2) GPU AMD cần OpenCL. ROCm đã bỏ Polaris/RX 580 từ lâu → dùng RUSTICL (Mesa).
#   3) Wayland hay làm Resolve đen màn hình → launcher ép chạy XWayland (xcb).
#
# CÁCH DÙNG:
#   Bước 1 (THỦ CÔNG): tải file cài từ https://www.blackmagicdesign.com/products/davinciresolve
#                      (phải đăng ký form, không tải tự động được). File dạng .zip.
#   Bước 2: chạy script này, trỏ tới file đã tải:
#       bash 01_install_davinci_resolve.sh ~/Downloads/DaVinci_Resolve_*_Linux.zip
#   hoặc để trống thì script tự dò trong ~/Downloads và /mnt/data:
#       bash 01_install_davinci_resolve.sh
#
# LƯU Ý: KHÔNG chạy bằng `sudo bash ...`. Chạy bằng user thường;
#        script tự gọi `sudo` cho từng bước cần quyền root. (Cài qua sudo toàn cục
#        có thể làm trình cài GUI không mở được màn hình trên Wayland.)

set -euo pipefail

# ---------- Tham số có thể chỉnh qua biến môi trường ----------
RESOLVE_ARCHIVE="${1:-${RESOLVE_ARCHIVE:-}}"   # đường dẫn .zip hoặc .run
INSTALL_DIR="/opt/resolve"                      # BMD cài cố định vào đây
WRAPPER="/usr/local/bin/davinci-resolve"        # launcher bọc env XWayland + OpenCL
WORKDIR="$(mktemp -d /tmp/resolve-install.XXXXXX)"
# -------------------------------------------------------------

log()  { echo -e "\e[1;32m[+]\e[0m $*"; }
warn() { echo -e "\e[1;33m[!]\e[0m $*"; }
err()  { echo -e "\e[1;31m[x]\e[0m $*" >&2; }
step() { echo -e "\n\e[1;36m===== $* =====\e[0m"; }

cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

# ----------------------------------------------------------------------------
# 0. Kiểm tra cơ bản
# ----------------------------------------------------------------------------
preflight() {
  step "0. Kiểm tra môi trường"

  if [[ $EUID -eq 0 ]]; then
    err "Đừng chạy bằng sudo/root. Hãy chạy: bash $0 <file.zip>"
    exit 1
  fi

  if ! command -v sudo >/dev/null; then err "Cần có sudo."; exit 1; fi

  # GPU AMD?
  if lspci -nn | grep -Eiq "VGA.*AMD|3D.*AMD|Display.*AMD"; then
    log "Phát hiện GPU AMD (driver amdgpu) — sẽ dùng OpenCL Rusticl."
  else
    warn "Không thấy GPU AMD rõ ràng. Script vẫn chạy nhưng OpenCL có thể cần chỉnh."
  fi

  # Dung lượng /opt (Resolve ~3-4GB)
  local avail_gb
  avail_gb=$(df -BG --output=avail /opt 2>/dev/null | tail -1 | tr -dc '0-9')
  if [[ -n "$avail_gb" && "$avail_gb" -lt 6 ]]; then
    warn "Ổ chứa /opt chỉ còn ${avail_gb}GB — Resolve cần ~4GB. Cân nhắc dọn chỗ."
  fi

  # RAM
  local ram_gb
  ram_gb=$(free -g | awk '/^Mem:/{print $2}')
  if [[ "$ram_gb" -lt 16 ]]; then
    warn "RAM ${ram_gb}GB < 16GB khuyến nghị. Dùng được nhưng dễ giật khi dựng 4K."
  fi
}

# ----------------------------------------------------------------------------
# 1. Tìm file cài (.zip / .run)
# ----------------------------------------------------------------------------
locate_archive() {
  step "1. Xác định file cài DaVinci Resolve"

  if [[ -z "$RESOLVE_ARCHIVE" ]]; then
    warn "Chưa truyền đường dẫn — đang dò trong ~/Downloads và /mnt/data ..."
    RESOLVE_ARCHIVE=$(find "$HOME/Downloads" /mnt/data "$HOME" -maxdepth 3 \
        \( -iname "DaVinci_Resolve*Linux.zip" -o -iname "DaVinci_Resolve*.run" \) \
        2>/dev/null | sort | tail -1 || true)
  fi

  if [[ -z "$RESOLVE_ARCHIVE" || ! -f "$RESOLVE_ARCHIVE" ]]; then
    err "Không tìm thấy file cài DaVinci Resolve."
    cat <<'EOF'

  ➜ Hãy tải thủ công (cần đăng ký form, không có link tải trực tiếp):
      https://www.blackmagicdesign.com/products/davinciresolve  → nút "Download"
      Chọn: Linux. File tải về dạng: DaVinci_Resolve_<ver>_Linux.zip

  Rồi chạy lại:
      bash 01_install_davinci_resolve.sh ~/Downloads/DaVinci_Resolve_<ver>_Linux.zip
EOF
    exit 1
  fi
  log "Dùng file: $RESOLVE_ARCHIVE"
}

# ----------------------------------------------------------------------------
# 2. Cài thư viện phụ thuộc + OpenCL (Rusticl)
# ----------------------------------------------------------------------------
# Cài "mềm": gói nào không có thì cảnh báo rồi bỏ qua (tên gói đổi giữa các bản
# Ubuntu, ví dụ libapr1 -> libapr1t64 trên 24.04+).
apt_soft_install() {
  local pkg got=()
  for pkg in "$@"; do
    if apt-cache show "$pkg" >/dev/null 2>&1; then
      got+=("$pkg")
    else
      warn "Bỏ qua gói không có trong apt: $pkg"
    fi
  done
  [[ ${#got[@]} -gt 0 ]] && sudo apt-get install -y --no-install-recommends "${got[@]}"
}

install_deps() {
  step "2. Cài thư viện phụ thuộc + OpenCL"
  log "Cập nhật apt..."
  sudo apt-get update -y

  log "Cài OpenCL (Rusticl/Mesa) + tiện ích kiểm tra..."
  apt_soft_install ocl-icd-libopencl1 mesa-opencl-icd clinfo

  log "Cài thư viện Qt/XCB/APR/FUSE mà Resolve cần..."
  apt_soft_install \
    libapr1t64 libapr1 libaprutil1t64 libaprutil1 \
    libfuse2t64 libfuse2 \
    libglu1-mesa libpng16-16t64 libpng16-16 \
    libxcb-cursor0 libxcb-xinerama0 libxcb-keysyms1 libxcb-composite0 \
    libxcb-randr0 libxcb-render-util0 libxcb-util1 libxcb-icccm4 \
    libxcb-image0 libxcb-shape0 libxkbcommon-x11-0 \
    libpango-1.0-0 libpangocairo-1.0-0 libgdk-pixbuf-2.0-0 \
    libnss3 libxslt1.1
}

# ----------------------------------------------------------------------------
# 3. Giải nén & chạy trình cài (silent)
# ----------------------------------------------------------------------------
run_installer() {
  step "3. Giải nén & cài đặt"

  local run_file=""
  case "$RESOLVE_ARCHIVE" in
    *.zip)
      log "Giải nén zip → $WORKDIR"
      command -v unzip >/dev/null || apt_soft_install unzip
      unzip -q -o "$RESOLVE_ARCHIVE" -d "$WORKDIR"
      run_file=$(find "$WORKDIR" -iname "DaVinci_Resolve*.run" | head -1)
      ;;
    *.run)
      run_file="$RESOLVE_ARCHIVE"
      ;;
    *)
      err "Định dạng không hỗ trợ: $RESOLVE_ARCHIVE (cần .zip hoặc .run)"; exit 1 ;;
  esac

  [[ -z "$run_file" ]] && { err "Không thấy file .run trong gói."; exit 1; }
  chmod +x "$run_file"
  log "Trình cài: $(basename "$run_file")"

  if [[ -d "$INSTALL_DIR" ]]; then
    warn "$INSTALL_DIR đã tồn tại — trình cài sẽ ghi đè/nâng cấp."
  fi

  # SKIP_PACKAGE_CHECK=1  → bỏ qua kiểm tra distro (BMD chỉ nhận RHEL).
  # -i -y                 → cài im lặng (unattended) vào /opt/resolve.
  log "Đang cài im lặng (xem tiến độ ngay dưới đây)..."
  if ! sudo env SKIP_PACKAGE_CHECK=1 "$run_file" -i -y; then
    err "Cài im lặng thất bại. Thử chạy trình cài đồ hoạ thủ công:"
    echo "    sudo env SKIP_PACKAGE_CHECK=1 \"$run_file\""
    exit 1
  fi

  [[ -x "$INSTALL_DIR/bin/resolve" ]] || { err "Cài xong nhưng không thấy $INSTALL_DIR/bin/resolve"; exit 1; }
  log "Đã cài binary vào $INSTALL_DIR"
}

# ----------------------------------------------------------------------------
# 4. Vô hiệu hoá các lib glib đóng gói kèm (tránh xung đột → Resolve mở được)
# ----------------------------------------------------------------------------
fix_bundled_libs() {
  step "4. Vô hiệu hoá lib glib xung đột trong $INSTALL_DIR/libs"
  local libs="$INSTALL_DIR/libs"
  [[ -d "$libs" ]] || { warn "Không thấy $libs — bỏ qua."; return; }

  sudo mkdir -p "$libs/disabled"
  local pat moved=0
  for pat in 'libglib-2.0.so*' 'libgio-2.0.so*' 'libgmodule-2.0.so*' \
             'libgobject-2.0.so*' 'libglibmm*'; do
    # shellcheck disable=SC2086
    if sudo bash -c "ls $libs/$pat >/dev/null 2>&1"; then
      sudo bash -c "mv $libs/$pat '$libs/disabled/' 2>/dev/null" && moved=1
    fi
  done
  if [[ $moved -eq 1 ]]; then
    log "Đã chuyển lib glib kèm theo vào $libs/disabled (dùng glib hệ thống thay thế)."
  else
    log "Không có lib glib kèm theo cần xử lý (bản này đã ổn)."
  fi
}

# ----------------------------------------------------------------------------
# 5. Tạo launcher bọc env (XWayland + Rusticl) & sửa .desktop
# ----------------------------------------------------------------------------
make_wrapper() {
  step "5. Tạo launcher $WRAPPER (ép XWayland + bật Rusticl OpenCL)"
  sudo tee "$WRAPPER" >/dev/null <<EOF
#!/usr/bin/env bash
# Launcher DaVinci Resolve — do script cài tự sinh.
#   QT_QPA_PLATFORM=xcb : ép chạy qua XWayland (tránh đen màn hình trên Wayland).
#   RUSTICL_ENABLE      : bật OpenCL Rusticl cho GPU AMD (RadeonSI/Polaris).
export QT_QPA_PLATFORM=xcb
export RUSTICL_ENABLE=radeonsi
# Nếu vẫn lỗi GPU, thử thêm: export RUSTICL_ENABLE=radeonsi,llvmpipe
exec "$INSTALL_DIR/bin/resolve" "\$@"
EOF
  sudo chmod +x "$WRAPPER"
  log "Đã tạo $WRAPPER"

  # Sửa file .desktop của BMD để icon trong menu cũng chạy qua wrapper.
  local desk
  for desk in /usr/share/applications/com.blackmagicdesign.resolve.desktop \
              /usr/share/applications/DaVinciResolve.desktop; do
    if [[ -f "$desk" ]]; then
      sudo sed -i "s|^Exec=.*|Exec=$WRAPPER %u|" "$desk"
      log "Đã trỏ $desk → $WRAPPER"
    fi
  done
  sudo update-desktop-database /usr/share/applications 2>/dev/null || true
}

# ----------------------------------------------------------------------------
# 6. Kiểm tra OpenCL
# ----------------------------------------------------------------------------
verify() {
  step "6. Kiểm tra OpenCL (Rusticl thấy GPU chưa)"
  if command -v clinfo >/dev/null; then
    if RUSTICL_ENABLE=radeonsi clinfo -l 2>/dev/null | grep -qiE "radeon|amd|rusticl"; then
      log "OpenCL Rusticl ĐÃ nhận GPU AMD:"
      RUSTICL_ENABLE=radeonsi clinfo -l 2>/dev/null | sed 's/^/    /'
    else
      warn "Rusticl chưa liệt kê GPU AMD. Resolve có thể báo 'GPU không hỗ trợ'."
      warn "Xem mục Troubleshooting trong README (thử ICD rusticl, hoặc amdgpu-pro)."
    fi
  else
    warn "Chưa có clinfo để kiểm tra OpenCL."
  fi
}

summary() {
  step "HOÀN TẤT"
  cat <<EOF
DaVinci Resolve đã cài tại : $INSTALL_DIR
Mở bằng lệnh               : davinci-resolve
Hoặc tìm icon trong menu ứng dụng.

LƯU Ý QUAN TRỌNG:
  • Bản FREE trên Linux KHÔNG đọc/xuất H.264 & H.265. Nếu import video báo
    "Media Offline" / màu đỏ → transcode trước bằng:
        bash 02_transcode_media.sh to-edit video.mp4
    (xuất ra DNxHR .mov để dựng). Khi render xong, đưa về H.264 bằng:
        bash 02_transcode_media.sh to-h264 ban_render.mov
  • Lần đầu mở sẽ hơi lâu (tạo cache). Kiên nhẫn ~30-60s.
  • Gỡ cài đặt: sudo $INSTALL_DIR/... hoặc xem README mục "Gỡ cài đặt".
EOF
}

main() {
  preflight
  locate_archive
  install_deps
  run_installer
  fix_bundled_libs
  make_wrapper
  verify
  summary
}

main "$@"
