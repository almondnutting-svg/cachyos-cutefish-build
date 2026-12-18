#!/usr/bin/env bash
# CachyOS preparation: stable repositories, mirror refresh, build tools, paru, Chaotic-AUR.
# Run as a regular user with sudo privileges. Do not run as root.

set -Eeuo pipefail

SCRIPT_NAME="${0##*/}"
LOG_DIR="${HOME}/.local/state/cachyos-prep"
mkdir -p "$LOG_DIR"
LOG_FILE="${LOG_DIR}/prepare-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
RESET='\033[0m'

info() { printf "${GREEN}[INFO]${RESET} %s\n" "$*"; }
warn() { printf "${YELLOW}[WARN]${RESET} %s\n" "$*"; }
die()  { printf "${RED}[ERROR]${RESET} %s\n" "$*" >&2; exit 1; }

[[ "${EUID}" -ne 0 ]] || die "Jalankan sebagai user biasa, bukan root. Script akan meminta sudo saat diperlukan."
command -v sudo >/dev/null 2>&1 || die "sudo tidak ditemukan."
command -v pacman >/dev/null 2>&1 || die "pacman tidak ditemukan. Script ini khusus CachyOS/Arch."
grep -qi 'cachyos' /etc/os-release || warn "Distro ini tidak terdeteksi sebagai CachyOS. Lanjut hanya jika memang berbasis Arch/CachyOS."

sudo -v

PACMAN_CONF=/etc/pacman.conf
BACKUP="${PACMAN_CONF}.backup-$(date +%Y%m%d-%H%M%S)"
info "Membuat backup ${PACMAN_CONF} -> ${BACKUP}"
sudo cp -a "$PACMAN_CONF" "$BACKUP"

info "Memastikan repositori Multilib aktif (stable)."
sudo python3 - "$PACMAN_CONF" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
lines = p.read_text().splitlines()
out = []
found = False
inside_multilib = False
for line in lines:
    m = re.match(r'^\s*#?\s*\[([^\]]+)\]\s*$', line)
    if m:
        if inside_multilib:
            found = True
        inside_multilib = m.group(1).strip() == "multilib"
        if inside_multilib:
            line = "[multilib]"
        out.append(line)
        continue
    if inside_multilib and re.match(r'^\s*#\s*Include\s*=\s*/etc/pacman\.d/mirrorlist\s*$', line):
        line = re.sub(r'^\s*#\s*', '', line)
    out.append(line)
if inside_multilib:
    found = True
if not found:
    out += ["", "# 32-bit application support", "[multilib]", "Include = /etc/pacman.d/mirrorlist"]
p.write_text("\n".join(out) + "\n")
PY

info "Memperbarui mirror CachyOS."
if command -v cachyos-rate-mirrors >/dev/null 2>&1; then
    sudo cachyos-rate-mirrors
else
    warn "cachyos-rate-mirrors tidak tersedia; mempertahankan mirrorlist CachyOS yang ada."
fi

info "Sinkronisasi dan full system upgrade."
sudo pacman -Syu --noconfirm

info "Memasang toolchain dasar."
sudo pacman -S --needed --noconfirm base-devel git curl wget ca-certificates python

info "Memasang paru (AUR helper) jika belum tersedia."
if ! command -v paru >/dev/null 2>&1; then
    BUILD_DIR="${HOME}/.cache/cachyos-prep/paru"
    mkdir -p "$(dirname "$BUILD_DIR")"
    if [[ -d "$BUILD_DIR/.git" ]]; then
        git -C "$BUILD_DIR" pull --ff-only
    else
        rm -rf "$BUILD_DIR"
        git clone https://aur.archlinux.org/paru.git "$BUILD_DIR"
    fi
    (
        cd "$BUILD_DIR"
        makepkg -si --noconfirm
    )
else
    info "paru sudah tersedia."
fi

info "Menyiapkan Chaotic-AUR menggunakan instruksi resmi."
if ! grep -qE '^\[chaotic-aur\][[:space:]]*$' "$PACMAN_CONF"; then
    sudo pacman-key --recv-key 3056513887B78AEB --keyserver keyserver.ubuntu.com
    sudo pacman-key --lsign-key 3056513887B78AEB
    sudo pacman -U --noconfirm \
      'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst' \
      'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst'
    printf '\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist\n' | sudo tee -a "$PACMAN_CONF" >/dev/null
else
    info "Chaotic-AUR sudah tercantum di pacman.conf; tidak menambahkan duplikat."
    if [[ ! -f /etc/pacman.d/chaotic-mirrorlist ]]; then
        warn "Entry Chaotic-AUR ada tetapi mirrorlist tidak ditemukan. Mengambil keyring dan mirrorlist resmi."
        sudo pacman-key --recv-key 3056513887B78AEB --keyserver keyserver.ubuntu.com
        sudo pacman-key --lsign-key 3056513887B78AEB
        sudo pacman -U --noconfirm \
          'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst' \
          'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst'
    fi
fi

info "Sinkronisasi database setelah repositori ditambahkan."
sudo pacman -Syu --noconfirm

info "Memeriksa repositori yang aktif."
pacman-conf --repo-list || true

info "Memeriksa tool yang tersedia."
printf 'paru: '; command -v paru || true
printf 'git:  '; command -v git || true
printf 'make: '; command -v make || true
printf 'nproc: '; nproc

cat <<EOF

${GREEN}Persiapan selesai.${RESET}
Log: ${LOG_FILE}
Backup pacman.conf: ${BACKUP}

Catatan:
- Stable repositori CachyOS/Arch yang sudah disediakan distro dipertahankan.
- Multilib dan Chaotic-AUR diaktifkan.
- Repositori testing tidak diaktifkan karena dapat memasang paket belum stabil.
- AUR helper paru tersedia untuk tahap build berikutnya.
EOF
