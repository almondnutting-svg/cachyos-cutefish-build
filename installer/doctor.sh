#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/lib/safety.sh"

MODE=installed
while (($#)); do
    case "$1" in
        --preflight) MODE=preflight; shift ;;
        --dm-ready) MODE=dm-ready; shift ;;
        --help|-h)
            printf 'Usage: ./doctor.sh [--preflight|--dm-ready]\n'
            exit 0 ;;
        *) cf_die "Unknown doctor option: $1" ;;
    esac
done

cf_prepare_workspace
cf_init_log doctor
failed=0
ok() { printf '  [ OK ] %s\n' "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; }
fail() { printf '  [FAIL] %s\n' "$*"; failed=1; }

cf_gpu_egl_check() {
    local output status es_line es_version
    cf_have eglinfo || { cf_error 'eglinfo is not installed (Arch package: mesa-utils).'; return 1; }
    status=0
    output="$(eglinfo -p gbm 2>&1)" || status=$?
    if (( status != 0 )); then
        printf '%s\n' "$output" | tail -n 18
        return 1
    fi
    grep -Eq 'EGL version string:' <<< "$output" || { printf '%s\n' "$output" | tail -n 18; return 1; }
    es_line="$(grep -m1 'OpenGL ES profile version string:' <<< "$output" || true)"
    [[ -n "$es_line" ]] || { printf '%s\n' "$output" | tail -n 18; return 1; }
    es_version="$(sed -nE 's/.*OpenGL ES ([0-9]+([.][0-9]+)?).*/\1/p' <<< "$es_line")"
    [[ -n "$es_version" ]] || { cf_error "Could not parse OpenGL ES version from: $es_line"; return 1; }
    awk -v version="$es_version" 'BEGIN { split(version, v, "[.]" ); exit !((v[1] + 0) > 2 || ((v[1] + 0) == 2 && (v[2] + 0) >= 0)) }' || {
        cf_error "OpenGL ES 2.0 or newer is required; detected $es_version."
        return 1
    }
    printf '%s\n' "$output" | grep -E 'EGL version string:|OpenGL ES profile version string:|EGL driver name:|OpenGL ES profile renderer:' | head -n 6
}

cf_detect_cpu_isa() {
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

printf '\nCutefish CachyOS Installer 0.2.0 — diagnostics (%s)\n' "$MODE"
printf 'Date: %s\nHost: %s / %s\n' "$(date -Is)" "$(uname -s)" "$(uname -m)"
if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    printf 'OS: %s\n' "${PRETTY_NAME:-unknown}"
fi

if [[ "$MODE" == preflight ]]; then
    printf '\n[Host compatibility]\n'
    if [[ "$(uname -m)" == x86_64 ]] && command -v pacman >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1; then
        ok 'x86_64 + pacman + systemd detected'
    else fail 'Requires x86_64 Arch/CachyOS with pacman and systemd'; fi
    if [[ -r /etc/os-release ]]; then
        id=''; id_like=''
        # shellcheck disable=SC1091
        . /etc/os-release
        id="${ID:-}"; id_like="${ID_LIKE:-}"
        if [[ "$id" == arch || "$id" == cachyos || " $id_like " == *' arch '* ]]; then ok "Arch-family distribution: ${PRETTY_NAME:-$id}"; else fail "Unsupported distribution: ${PRETTY_NAME:-unknown}"; fi
    else fail '/etc/os-release is unavailable'; fi
    command -v sudo >/dev/null 2>&1 && ok 'sudo available' || fail 'sudo is required'
    isa="$(cf_detect_cpu_isa)"
    ok "CPU ISA level: $isa"
    if [[ -r /etc/pacman.conf ]]; then
        if [[ "$isa" != x86-64-v4 ]] && grep -qE '^\[cachyos-(core-|extra-)?v4\]' /etc/pacman.conf; then
            fail "pacman.conf enables x86-64-v4 repos on a $isa CPU"
        elif [[ "$isa" != x86-64-v3 && "$isa" != x86-64-v4 ]] && grep -qE '^\[cachyos-(core-|extra-)?v3\]' /etc/pacman.conf; then
            fail "pacman.conf enables x86-64-v3 repos on a $isa CPU"
        else
            ok 'Configured pacman repositories are ISA-compatible'
        fi
    fi

    printf '\n[Disk and memory]\n'
    free_kib="$(df -Pk -- "$CUTEFISH_WORKDIR" | awk 'NR == 2 {print $4}')"
    [[ "$free_kib" =~ ^[0-9]+$ ]] || fail 'Could not determine free space for the workspace filesystem.'
    free_gib="$(awk -v kb="$free_kib" 'BEGIN {printf "%.1f", kb/1048576}')"
    if [[ "$CUTEFISH_PROFILE" == full ]]; then min_gib="${CF_MIN_FREE_GIB:-45}"; else min_gib="${CF_MIN_FREE_GIB:-35}"; fi
    if ! [[ "$min_gib" =~ ^[1-9][0-9]*(\.[0-9]+)?$ ]]; then fail "Invalid CF_MIN_FREE_GIB value: $min_gib"; min_gib=45; fi
    if awk -v free_kib="$free_kib" -v min_gib="$min_gib" 'BEGIN {exit !(free_kib >= min_gib * 1048576)}'; then
        ok "${free_gib} GiB free in workspace filesystem (minimum ${min_gib} GiB)"
    else fail "Only ${free_gib} GiB free; at least ${min_gib} GiB is required for this source build. Free space or choose a larger CUTEFISH_WORKDIR."; fi
    tmp_free_kib="$(df -Pk -- /tmp | awk 'NR == 2 {print $4}')"
    if [[ "$tmp_free_kib" =~ ^[0-9]+$ ]] && (( tmp_free_kib < 4194304 )); then
        ok "/tmp has $(awk -v kb="$tmp_free_kib" 'BEGIN {printf "%.1f", kb/1048576}') GiB free; build.sh redirects TMPDIR to $CUTEFISH_TMP_DIR"
    fi
    mem_kib="$(cf_effective_memory_kib)"
    mem_gib="$(awk -v kb="$mem_kib" 'BEGIN {printf "%.1f", kb/1048576}')"
    if awk -v m="$mem_gib" 'BEGIN {exit !(m >= 8)}'; then
        ok "${mem_gib} GiB RAM detected"
    else
        warn "Only ${mem_gib} GiB RAM detected. Defaulting to --jobs 1; Skia/PDFium remain memory-heavy even with swap/ZRAM."
    fi
    swap_gib="$(swapon --show --noheadings --bytes 2>/dev/null | awk '{s += $3} END {printf "%.1f", s/1073741824}')"
    warn "Active swap: ${swap_gib} GiB (swap can reduce OOM risk but does not replace RAM)."

    printf '\n[Workspace and privileged transaction state]\n'
    ok "Workspace is owned by UID $(id -u): $CUTEFISH_WORKDIR"
    if sudo -n true 2>/dev/null; then
        protected_stale="$(sudo -n find "$CF_TRANSACTION_ROOT" -mindepth 1 -maxdepth 1 -type d -name '.install-transaction.*' -print -quit 2>/dev/null || true)"
        legacy_stale=''
        shopt -s nullglob
        legacy_transactions=("$CUTEFISH_WORKDIR"/.install-transaction.*)
        (( ${#legacy_transactions[@]} )) && legacy_stale="${legacy_transactions[0]}"
        if [[ -n "$protected_stale" || -n "$legacy_stale" ]]; then
            fail "Interrupted privileged transaction detected: ${protected_stale:-$legacy_stale}. Run ./recover.sh before retrying."
        else
            ok 'No interrupted privileged file-install transaction found'
        fi
    else
        warn 'Could not inspect root-owned transaction storage without a sudo prompt; install.sh will check it after obtaining sudo access.'
    fi
    if [[ "$CUTEFISH_PROFILE" == full ]]; then
        warn 'Full profile builds every optional application; --core reduces compile time and disk pressure.'
    fi
else
    printf '\n[Installed desktop]\n'
    for bin in cutefish-compositor cutefish-session cutefish-wayland-session cutefish-dm cutefish-filemanager cutefish-settings cutefish-terminal; do
        if command -v "$bin" >/dev/null 2>&1; then ok "$bin installed"; else fail "$bin not found in PATH"; fi
    done
    if [[ "$CUTEFISH_PROFILE" == full ]]; then
        for app_check in \
            "cutefish-text-editor|/usr/share/applications/cutefish-text-editor.desktop|Text Editor" \
            "cutefish-system-monitor|/usr/share/applications/cutefish-system-monitor.desktop|System Monitor"; do
            IFS='|' read -r app_bin app_desktop app_label <<< "$app_check"
            if command -v "$app_bin" >/dev/null 2>&1 && [[ -f "$app_desktop" ]]; then
                ok "$app_label installed independently ($app_bin + $app_desktop)"
            else
                fail "$app_label missing ($app_bin or $app_desktop)"
            fi
        done
    fi
    session_found=0
    for file in /usr/share/wayland-sessions/*.desktop; do
        [[ -f "$file" ]] || continue
        if grep -Eqi '^(Name=.*Cutefish|Exec=.*cutefish)' "$file"; then
            ok "Wayland session entry found: $file"; session_found=1; break
        fi
    done
    (( session_found == 1 )) || fail 'Cutefish Wayland session desktop entry missing'

    if systemctl is-active --quiet systemd-logind.service; then ok 'systemd-logind.service active'; else fail 'systemd-logind.service is not active'; fi
    if systemctl cat cutefish-dm.service >/dev/null 2>&1; then ok 'cutefish-dm.service unit is installed'; else fail 'cutefish-dm.service unit is missing'; fi
    if [[ -x /usr/libexec/cutefish-dm-helper || -x /usr/lib/cutefish-dm-helper ]]; then
        ok 'cutefish-dm-helper executable present'
    else
        fail 'cutefish-dm-helper executable missing'
    fi
    for pam_file in /etc/pam.d/cutefish-dm /etc/pam.d/cutefish-dm-greeter /etc/pam.d/cutefish-auth; do
        if [[ -f "$pam_file" ]]; then
            if grep -q 'common-auth\|common-session\|common-account' "$pam_file"; then
                fail "Debian PAM reference found in $pam_file (incompatible with Arch/CachyOS)"
            else
                ok "PAM configuration present: $pam_file"
            fi
        else
            fail "Missing PAM configuration: $pam_file"
        fi
    done
    if [[ -d /dev/dri ]] && compgen -G '/dev/dri/card[0-9]*' >/dev/null; then
        ok 'DRM/KMS card node present'
    else fail 'No DRM/KMS card device under /dev/dri'; fi

    if pkg-config --exists egl glesv2 gbm; then ok 'EGL, GLESv2 and GBM pkg-config modules present'; else fail 'EGL/GLESv2/GBM development modules missing'; fi
    if cf_gpu_egl_check; then ok 'GBM EGL + OpenGL ES graphics initialization passed'; else
        if [[ "$MODE" == dm-ready ]]; then fail 'GBM EGL/OpenGL ES 2-capable driver could not be initialized'; else warn 'GBM EGL/OpenGL ES runtime check did not pass'; fi
    fi

    if pkg-config --atleast-version=1.23 wayland-client; then ok "Wayland $(pkg-config --modversion wayland-client)"; else fail 'Wayland client >= 1.23 missing'; fi
    if pkg-config --atleast-version=1.39 wayland-protocols; then ok "wayland-protocols $(pkg-config --modversion wayland-protocols)"; else fail 'wayland-protocols >= 1.39 missing'; fi
    if pkg-config --atleast-version=0.3.65 libpipewire-0.3; then ok "PipeWire $(pkg-config --modversion libpipewire-0.3)"; else fail 'PipeWire >= 0.3.65 missing'; fi

    printf '\n[Display manager state]\n'
    if systemctl is-enabled cutefish-dm.service >/dev/null 2>&1; then ok 'Cutefish DM is enabled'; else warn 'Cutefish DM is not enabled'; fi
    if systemctl is-active cutefish-dm.service >/dev/null 2>&1; then ok 'Cutefish DM is active'; else warn 'Cutefish DM is not active (expected before reboot)'; fi
    if [[ -L /etc/systemd/system/display-manager.service ]]; then
        printf '       display-manager.service -> %s\n' "$(readlink -f /etc/systemd/system/display-manager.service)"
    else warn 'No display-manager.service symlink is set'; fi
    if getent passwd cutefish-greeter >/dev/null; then ok 'cutefish-greeter account exists'; else warn 'cutefish-greeter account has not been created yet'; fi
fi

printf '\nResult: '
if (( failed == 0 )); then printf 'No blocking issues detected.\n'; else printf 'One or more blocking issues detected; do not enable Cutefish DM.\n'; fi
exit "$failed"
