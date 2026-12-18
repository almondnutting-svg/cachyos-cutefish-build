#!/usr/bin/env bash
# CachyOS preparation: CPU ISA verification, mirror ranking, optional Multilib/Chaotic-AUR,
# base toolchain installation, optional paru setup, and explicit system upgrade.
# Run as a normal user with sudo privileges; never run as root.

set -Eeuo pipefail

LOG_DIR="${HOME}/.local/state/cachyos-prep"
mkdir -p -- "$LOG_DIR"
LOG_FILE="${LOG_DIR}/prepare-$(date +%Y%m%d-%H%M%S).log"

WITH_MULTILIB=ask
WITH_CHAOTIC_AUR=ask
WITH_PARU=ask
DO_RATE_MIRRORS=1
DO_UPGRADE=ask
ASSUME_YES=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
CachyOS Preparation Script

Usage:
  ./scripts/00-prepare-cachyos.sh [options]

Options:
  --with-multilib       Enable [multilib] in /etc/pacman.conf if not already active
  --without-multilib    Leave [multilib] unchanged
  --with-chaotic-aur    Configure Chaotic-AUR keyring, mirrorlist, and repo block
  --without-chaotic-aur Do not add Chaotic-AUR (default in non-interactive --yes unless requested)
  --with-paru           Install paru AUR helper if missing
  --without-paru        Skip paru installation
  --upgrade             Run pacman -Syu after repository preparation
  --skip-upgrade        Skip full system upgrade (note: installing packages later still needs -Syu)
  --skip-mirrors        Skip cachyos-rate-mirrors
  --yes, -y             Accept prompts automatically (non-interactive)
  --dry-run             Inspect CPU ISA, pacman.conf, and planned actions without modifying system
  --help, -h            Show this help

Notes:
  - Official CachyOS optimized repos (x86-64-v3/v4) are only valid if your CPU supports those ISA levels.
    This script detects hardware ISA support and never enables unsupported v3/v4 repositories.
  - AUR is a recipe repository (built via makepkg/paru), not a pacman binary repository.
  - Chaotic-AUR is a third-party binary repository, not an official CachyOS repository.
USAGE
}

while (($#)); do
    case "$1" in
        --with-multilib) WITH_MULTILIB=1; shift ;;
        --without-multilib) WITH_MULTILIB=0; shift ;;
        --with-chaotic-aur) WITH_CHAOTIC_AUR=1; shift ;;
        --without-chaotic-aur) WITH_CHAOTIC_AUR=0; shift ;;
        --with-paru) WITH_PARU=1; shift ;;
        --without-paru) WITH_PARU=0; shift ;;
        --upgrade) DO_UPGRADE=1; shift ;;
        --skip-upgrade) DO_UPGRADE=0; shift ;;
        --skip-mirrors) DO_RATE_MIRRORS=0; shift ;;
        --yes|-y) ASSUME_YES=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf '[ERROR] Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done

exec > >(tee -a "$LOG_FILE") 2>&1

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
RESET='\033[0m'

info() { printf '%b[INFO]%b %s\n' "$GREEN" "$RESET" "$*"; }
warn() { printf '%b[WARN]%b %s\n' "$YELLOW" "$RESET" "$*"; }
die()  { printf '%b[ERROR]%b %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }

[[ "${EUID}" -ne 0 ]] || die 'Run as a normal user, not root. The script requests sudo only for privileged steps.'
command -v sudo >/dev/null 2>&1 || die 'sudo is required.'
command -v pacman >/dev/null 2>&1 || die 'pacman is required. This script targets CachyOS/Arch Linux.'
command -v python3 >/dev/null 2>&1 || die 'python3 is required.'

if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" != cachyos && "${ID:-}" != arch && " ${ID_LIKE:-} " != *' arch '* ]]; then
        die "Unsupported distribution: ${PRETTY_NAME:-unknown}. Requires CachyOS or Arch Linux."
    fi
    [[ "${ID:-}" == cachyos ]] || warn "Distribution detected as ${PRETTY_NAME:-$ID}, not CachyOS."
fi

[[ "$(uname -m)" == x86_64 ]] || die "Unsupported architecture: $(uname -m). x86_64 is required."

if [[ -e /var/lib/pacman/db.lck ]]; then
    die 'Pacman database lock exists (/var/lib/pacman/db.lck). Wait for any active package manager to finish.'
fi

detect_cpu_isa() {
    local hwcaps
    hwcaps="$(/lib/ld-linux-x86-64.so.2 --help 2>/dev/null || true)"
    if grep -Eq 'x86-64-v4[[:space:]]*\(supported' <<< "$hwcaps"; then
        printf 'x86-64-v4'
    elif grep -Eq 'x86-64-v3[[:space:]]*\(supported' <<< "$hwcaps"; then
        printf 'x86-64-v3'
    elif grep -Eq 'x86-64-v2[[:space:]]*\(supported' <<< "$hwcaps"; then
        printf 'x86-64-v2'
    else
        printf 'x86-64'
    fi
}

CPU_ISA="$(detect_cpu_isa)"
info "Detected CPU ISA level: $CPU_ISA"

PACMAN_CONF=/etc/pacman.conf
[[ -r "$PACMAN_CONF" ]] || die "Cannot read $PACMAN_CONF"

# Warn if user already has v3/v4 repos enabled on an unsupported CPU.
if [[ "$CPU_ISA" != x86-64-v4 ]] && grep -qE '^\[cachyos-(core-|extra-)?v4\]' "$PACMAN_CONF"; then
    warn "Repository config contains x86-64-v4 entries, but this CPU only supports $CPU_ISA!"
fi
if [[ "$CPU_ISA" != x86-64-v3 && "$CPU_ISA" != x86-64-v4 ]] && grep -qE '^\[cachyos-(core-|extra-)?v3\]' "$PACMAN_CONF"; then
    warn "Repository config contains x86-64-v3 entries, but this CPU only supports $CPU_ISA!"
fi

confirm_choice() {
    local prompt="$1" default_ans="$2" reply
    if (( ASSUME_YES )); then
        [[ "$default_ans" == y ]] && return 0 || return 1
    fi
    read -r -p "$prompt " reply
    if [[ -z "$reply" ]]; then
        [[ "$default_ans" == y ]] && return 0 || return 1
    fi
    [[ "$reply" =~ ^[Yy]$ ]]
}

if [[ "$WITH_MULTILIB" == ask ]]; then
    if grep -qE '^\[multilib\][[:space:]]*$' "$PACMAN_CONF"; then
        WITH_MULTILIB=1
    elif (( DRY_RUN )); then
        WITH_MULTILIB=0
    elif confirm_choice 'Enable [multilib] repository in /etc/pacman.conf? [Y/n]' y; then
        WITH_MULTILIB=1
    else
        WITH_MULTILIB=0
    fi
fi

if [[ "$WITH_CHAOTIC_AUR" == ask ]]; then
    if grep -qE '^\[chaotic-aur\][[:space:]]*$' "$PACMAN_CONF"; then
        WITH_CHAOTIC_AUR=1
    elif (( DRY_RUN || ASSUME_YES )); then
        # Third-party binary repository stays opt-in in unattended mode.
        WITH_CHAOTIC_AUR=0
    elif confirm_choice 'Enable third-party [chaotic-aur] binary repository? [y/N]' n; then
        WITH_CHAOTIC_AUR=1
    else
        WITH_CHAOTIC_AUR=0
    fi
fi

if [[ "$WITH_PARU" == ask ]]; then
    if command -v paru >/dev/null 2>&1; then
        WITH_PARU=0
    elif (( DRY_RUN )); then
        WITH_PARU=1
    elif confirm_choice 'Install paru AUR helper (needed only if installing AUR packages manually)? [Y/n]' y; then
        WITH_PARU=1
    else
        WITH_PARU=0
    fi
fi

if [[ "$DO_UPGRADE" == ask ]]; then
    if (( DRY_RUN )); then
        DO_UPGRADE=1
    elif (( ASSUME_YES )); then
        DO_UPGRADE=1
    elif confirm_choice 'Run full system synchronization and upgrade (pacman -Syu)? [Y/n]' y; then
        DO_UPGRADE=1
    else
        DO_UPGRADE=0
    fi
fi

multilib_needs_edit=0
if (( WITH_MULTILIB )) && ! python3 - "$PACMAN_CONF" <<'PY'
import pathlib, re, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
in_multilib = False
active_header = False
active_include = False
for line in lines:
    if re.match(r'^\s*\[multilib\]\s*$', line):
        in_multilib = True
        active_header = True
        continue
    if re.match(r'^\s*\[[^\]]+\]\s*$', line):
        in_multilib = False
    if in_multilib and re.match(r'^\s*Include\s*=\s*/etc/pacman\.d/mirrorlist\s*$', line):
        active_include = True
raise SystemExit(0 if (active_header and active_include) else 1)
PY
then
    multilib_needs_edit=1
fi

chaotic_needs_edit=0
if (( WITH_CHAOTIC_AUR )); then
    if ! grep -qE '^\[chaotic-aur\][[:space:]]*$' "$PACMAN_CONF" || [[ ! -f /etc/pacman.d/chaotic-mirrorlist ]]; then
        chaotic_needs_edit=1
    fi
fi

info "Planned actions:"
info "  CPU ISA:        $CPU_ISA (safe CachyOS baseline repo preserved; v3/v4 not forced)"
info "  Multilib:       $( (( WITH_MULTILIB )) && echo "enabled (edit needed: $multilib_needs_edit)" || echo "unchanged" )"
info "  Rate mirrors:   $( (( DO_RATE_MIRRORS )) && echo "yes (if cachyos-rate-mirrors present)" || echo "skipped" )"
info "  System upgrade: $( (( DO_UPGRADE )) && echo "pacman -Syu" || echo "skipped" )"
info "  Base tools:     base-devel git curl wget ca-certificates python"
info "  Paru AUR:       $( (( WITH_PARU )) && echo "install if missing" || echo "unchanged/skipped" )"
info "  Chaotic-AUR:    $( (( WITH_CHAOTIC_AUR )) && echo "enabled (setup needed: $chaotic_needs_edit)" || echo "not enabled" )"

if (( DRY_RUN )); then
    info 'Dry-run mode active; no system files or packages were modified.'
    info "Log: $LOG_FILE"
    exit 0
fi

sudo -v || die 'Could not obtain sudo authorization.'

if (( multilib_needs_edit || chaotic_needs_edit )); then
    BACKUP="${PACMAN_CONF}.backup-$(date +%Y%m%d-%H%M%S)"
    info "Backing up ${PACMAN_CONF} -> ${BACKUP}"
    sudo cp -a -- "$PACMAN_CONF" "$BACKUP"
else
    BACKUP='(none; pacman.conf already matched)'
fi

if (( multilib_needs_edit )); then
    info 'Enabling [multilib] cleanly in /etc/pacman.conf.'
    tmp_conf="$(mktemp)"
    python3 - "$PACMAN_CONF" "$tmp_conf" <<'PY'
import pathlib, re, sys
src = pathlib.Path(sys.argv[1]).read_text().splitlines()
out = []
found_active = False
inside_multilib = False
for line in src:
    m = re.match(r'^\s*#?\s*\[([^\]]+)\]\s*$', line)
    if m:
        if inside_multilib:
            found_active = True
        inside_multilib = (m.group(1).strip() == "multilib")
        if inside_multilib:
            line = "[multilib]"
        out.append(line)
        continue
    if inside_multilib and re.match(r'^\s*#\s*Include\s*=\s*/etc/pacman\.d/mirrorlist\s*$', line):
        line = re.sub(r'^\s*#\s*', '', line)
    out.append(line)
if inside_multilib:
    found_active = True
if not found_active:
    out += ["", "# 32-bit application support", "[multilib]", "Include = /etc/pacman.d/mirrorlist"]
pathlib.Path(sys.argv[2]).write_text("\n".join(out) + "\n")
PY
    sudo install -o root -g root -m 0644 -- "$tmp_conf" "$PACMAN_CONF"
    rm -f -- "$tmp_conf"
fi

if (( DO_RATE_MIRRORS )); then
    if command -v cachyos-rate-mirrors >/dev/null 2>&1; then
        info 'Refreshing CachyOS mirrorlist with cachyos-rate-mirrors.'
        sudo cachyos-rate-mirrors
    else
        warn 'cachyos-rate-mirrors is not installed; keeping existing mirrorlist.'
    fi
fi

PACMAN_CONFIRM_ARGS=()
if (( ASSUME_YES )); then
    PACMAN_CONFIRM_ARGS+=(--noconfirm)
fi

if (( DO_UPGRADE )); then
    info 'Synchronizing package databases and performing full system upgrade.'
    sudo pacman -Syu "${PACMAN_CONFIRM_ARGS[@]}"
else
    info 'Skipping full system upgrade as requested (--skip-upgrade).'
fi

info 'Ensuring base build tools are installed.'
if (( DO_UPGRADE )); then
    sudo pacman -S --needed "${PACMAN_CONFIRM_ARGS[@]}" base-devel git curl wget ca-certificates python
else
    warn 'Skipping package install when --skip-upgrade is set to avoid partial-upgrade hazards on Arch.'
    warn 'Run with --upgrade (default) before building Cutefish.'
fi

if (( WITH_PARU )) && ! command -v paru >/dev/null 2>&1; then
    if ! (( DO_UPGRADE )); then
        die 'Cannot safely build paru when --skip-upgrade is active. Re-run with --upgrade.'
    fi
    if pacman -Si paru >/dev/null 2>&1; then
        info 'Installing paru from configured pacman repository.'
        sudo pacman -S --needed "${PACMAN_CONFIRM_ARGS[@]}" paru
    else
        CACHE_PARENT="${HOME}/.cache/cachyos-prep"
        BUILD_DIR="${CACHE_PARENT}/paru"
        mkdir -p -- "$CACHE_PARENT"
        if [[ -d "$BUILD_DIR/.git" ]]; then
            origin_url="$(git -C "$BUILD_DIR" remote get-url origin 2>/dev/null || true)"
            [[ "$origin_url" == https://aur.archlinux.org/paru.git ]] || die "Unexpected paru git origin at $BUILD_DIR: $origin_url"
            git -C "$BUILD_DIR" pull --ff-only
        elif [[ -e "$BUILD_DIR" || -L "$BUILD_DIR" ]]; then
            QUARANTINE="${BUILD_DIR}.unrecognized-$(date +%Y%m%d-%H%M%S)"
            warn "Existing path $BUILD_DIR is not a valid paru checkout; moving it to $QUARANTINE instead of deleting."
            mv -- "$BUILD_DIR" "$QUARANTINE"
            git clone https://aur.archlinux.org/paru.git "$BUILD_DIR"
        else
            git clone https://aur.archlinux.org/paru.git "$BUILD_DIR"
        fi
        (
            cd "$BUILD_DIR"
            makepkg -si "${PACMAN_CONFIRM_ARGS[@]}"
        )
    fi
fi

if (( WITH_CHAOTIC_AUR && chaotic_needs_edit )); then
    info 'Configuring third-party Chaotic-AUR keyring and mirrorlist.'
    sudo pacman-key --recv-key 3056513887B78AEB --keyserver keyserver.ubuntu.com
    sudo pacman-key --lsign-key 3056513887B78AEB
    sudo pacman -U "${PACMAN_CONFIRM_ARGS[@]}" \
        'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst' \
        'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst'
    if ! grep -qE '^\[chaotic-aur\][[:space:]]*$' "$PACMAN_CONF"; then
        tmp_conf="$(mktemp)"
        cat -- "$PACMAN_CONF" > "$tmp_conf"
        printf '\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist\n' >> "$tmp_conf"
        sudo install -o root -g root -m 0644 -- "$tmp_conf" "$PACMAN_CONF"
        rm -f -- "$tmp_conf"
    fi
    if (( DO_UPGRADE )); then
        info 'Refreshing package databases after adding Chaotic-AUR.'
        sudo pacman -Syu "${PACMAN_CONFIRM_ARGS[@]}"
    else
        sudo pacman -Sy "${PACMAN_CONFIRM_ARGS[@]}"
    fi
fi

info 'Active pacman repositories:'
pacman-conf --repo-list || true
info 'Available tools:'
for tool in git make cmake ninja clang paru; do
    printf '  %-8s %s\n' "${tool}:" "$(command -v "$tool" 2>/dev/null || echo 'not installed')"
done
printf '  %-8s %s\n' 'nproc:' "$(nproc)"

cat <<EOF

${GREEN}Preparation finished.${RESET}
Log: $LOG_FILE
Backup pacman.conf: $BACKUP
CPU ISA: $CPU_ISA
EOF
