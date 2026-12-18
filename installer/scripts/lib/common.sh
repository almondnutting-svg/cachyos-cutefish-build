#!/usr/bin/env bash
# Shared runtime configuration and helpers.
set -Eeuo pipefail
IFS=$'\n\t'
umask 077

CF_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export CF_ROOT
: "${CUTEFISH_WORKDIR:=${HOME}/.cache/cutefish-cachyos}"
: "${CUTEFISH_SOURCE_DIR:=${CUTEFISH_WORKDIR}/upstream}"
: "${CUTEFISH_BUILD_DIR:=${CUTEFISH_WORKDIR}/build}"
: "${CUTEFISH_STATE_DIR:=${CUTEFISH_WORKDIR}/state}"
: "${CUTEFISH_LOG_DIR:=${CUTEFISH_WORKDIR}/logs}"
: "${CUTEFISH_TMP_DIR:=${CUTEFISH_WORKDIR}/tmp}"

# Detect whether a value was explicitly supplied by the caller. Saved state is
# used for management commands, but explicit environment/CLI values win.
CF_ENV_PROFILE_SET=${CUTEFISH_PROFILE+x}
CF_ENV_JOBS_SET=${JOBS+x}
CF_ENV_COMPUTER_SET=${WITH_COMPUTER_USE+x}
CF_ENV_BUILD_TYPE_SET=${BUILD_TYPE+x}
: "${CUTEFISH_PROFILE:=full}"
: "${WITH_COMPUTER_USE:=0}"
: "${BUILD_TYPE:=Release}"

cf_effective_memory_kib() {
    local host_kib limit current file
    host_kib="$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null || printf '0')"
    limit=''
    for file in /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes; do
        [[ -r "$file" ]] || continue
        current="$(<"$file")"
        if [[ "$current" =~ ^[0-9]+$ ]] && (( current > 0 && current < 9000000000000000000 )); then
            limit=$((current / 1024))
            break
        fi
    done
    if [[ "$host_kib" =~ ^[0-9]+$ ]] && (( host_kib > 0 )); then
        if [[ "$limit" =~ ^[0-9]+$ ]] && (( limit < host_kib )); then printf '%s' "$limit"; else printf '%s' "$host_kib"; fi
    else
        printf '%s' "${limit:-0}"
    fi
}

cf_detect_jobs() {
    local nproc_count mem_kib
    nproc_count="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || printf '1')"
    mem_kib="$(cf_effective_memory_kib)"
    # Skia/PDFium and C++ translation units are memory-intensive. One job is
    # the safe default below 8 GiB; otherwise cap automatic parallelism at 4.
    if [[ ! "$mem_kib" =~ ^[0-9]+$ ]] || (( mem_kib == 0 || mem_kib < 8388608 )); then
        printf '1'
    elif (( nproc_count > 4 )); then
        printf '4'
    else
        printf '%s' "$nproc_count"
    fi
}

cf_prepare_ninja_wrapper() {
    local bindir="${CUTEFISH_WORKDIR}/bin" wrapper temporary
    [[ -x /usr/bin/ninja ]] || cf_die 'Expected /usr/bin/ninja from the Arch ninja package.'
    mkdir -p -- "$bindir"
    [[ -d "$bindir" && ! -L "$bindir" ]] || cf_die "Ninja wrapper directory is not a real directory: $bindir"
    [[ "$(stat -c '%u' -- "$bindir")" == "$(id -u)" ]] || cf_die "Ninja wrapper directory is not user-owned: $bindir"
    chmod 0700 -- "$bindir"
    wrapper="${bindir}/ninja"
    temporary="$(mktemp "${bindir}/.ninja-wrapper.XXXXXX")"
    cat > "$temporary" <<EOF
#!/usr/bin/env bash
set -Eeuo pipefail
args=()
skip_next=0
for arg in "\$@"; do
    if (( skip_next )); then skip_next=0; continue; fi
    case "\$arg" in
        -j|--jobs) skip_next=1 ;;
        -j[0-9]*|--jobs=*) ;;
        *) args+=("\$arg") ;;
    esac
done
exec /usr/bin/ninja -j ${JOBS} "\${args[@]}"
EOF
    chmod 0700 -- "$temporary"
    mv -fT -- "$temporary" "$wrapper"
    export PATH="${bindir}:$PATH"
    cf_log "Ninja parallelism is capped at ${JOBS} job(s), including upstream Skia/PDFium helper scripts."
}
: "${JOBS:=$(cf_detect_jobs)}"

cf_error() { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; }
cf_warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
cf_log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
cf_die() { cf_error "$*"; exit 1; }
cf_have() { command -v "$1" >/dev/null 2>&1; }
cf_require() { cf_have "$1" || cf_die "Required command not found: $1"; }
cf_is_root() { [[ ${EUID:-$(id -u)} -eq 0 ]]; }
cf_require_nonroot() {
    cf_is_root && cf_die 'Run this command as your normal user, without sudo. The installer requests sudo only for privileged operations.'
}
cf_require_sudo() {
    cf_have sudo || cf_die 'sudo is required for package installation and system changes.'
    sudo -v || cf_die 'Could not obtain sudo authorization.'
}

cf_acquire_lock() {
    cf_require flock
    local lock_dir="${CUTEFISH_STATE_DIR}/locks"
    local lock_file="${CUTEFISH_STATE_DIR}/locks/installer.lock"
    local home_real global_lock_file meta inherited_target
    home_real="$(realpath -e -- "$HOME" 2>/dev/null)" || cf_die "Cannot resolve the user's home directory: $HOME"
    [[ -d "$home_real" && "$(stat -c '%u' -- "$home_real")" == "$(id -u)" ]] ||
        cf_die "The resolved home directory must be a real directory owned by the current user: $home_real"
    global_lock_file="${home_real%/}/.cutefish-cachyos-installer.global.lock"

    if [[ "${CF_LOCK_HELD:-0}" == 1 ]]; then
        [[ "${CF_LOCK_FD:-}" =~ ^[0-9]+$ ]] || cf_die 'A claimed inherited workspace lock has no valid file descriptor.'
        inherited_target="$(readlink -f -- "/proc/self/fd/${CF_LOCK_FD}" 2>/dev/null || true)"
        [[ "$inherited_target" == "$lock_file" ]] || cf_die 'The inherited workspace lock descriptor does not point to this installer lock file.'
        flock -n "$CF_LOCK_FD" || cf_die 'The inherited workspace lock is not held by this process tree.'
        [[ "${CF_GLOBAL_LOCK_FD:-}" =~ ^[0-9]+$ ]] || cf_die 'A claimed inherited global lock has no valid file descriptor.'
        inherited_target="$(readlink -f -- "/proc/self/fd/${CF_GLOBAL_LOCK_FD}" 2>/dev/null || true)"
        [[ "$inherited_target" == "$global_lock_file" ]] || cf_die 'The inherited global lock descriptor does not point to this installer lock file.'
        flock -n "$CF_GLOBAL_LOCK_FD" || cf_die 'The inherited global lock is not held by this process tree.'
        return 0
    fi

    # Serialize every installer transaction for this user, even when the
    # workspace is overridden. All workspaces still share /usr and systemd.
    if [[ -e "$global_lock_file" || -L "$global_lock_file" ]]; then
        [[ -f "$global_lock_file" && ! -L "$global_lock_file" ]] || cf_die "Global installer lock must be a regular non-symlink file: $global_lock_file"
        meta="$(stat -c '%u:%a:%h' -- "$global_lock_file")" || cf_die "Cannot inspect global installer lock: $global_lock_file"
        [[ "$meta" == "$(id -u):600:1" ]] || cf_die "Global installer lock must be current-user-owned mode 0600 with one hard link: $global_lock_file (found $meta)"
    else
        (umask 077; set -o noclobber; : > "$global_lock_file") 2>/dev/null || {
            [[ -f "$global_lock_file" && ! -L "$global_lock_file" ]] || cf_die "Could not safely create global installer lock: $global_lock_file"
        }
    fi
    exec {CF_GLOBAL_LOCK_FD}>>"$global_lock_file" || cf_die "Cannot open global installer lock: $global_lock_file"
    flock -n "$CF_GLOBAL_LOCK_FD" || cf_die 'Another Cutefish installer/build/update/recovery operation is already running for this user (possibly in another workspace).'

    [[ -d "$lock_dir" && ! -L "$lock_dir" ]] || cf_die "Installer lock directory is missing or unsafe: $lock_dir"
    [[ "$(stat -c '%u:%a' -- "$lock_dir")" == "$(id -u):700" ]] || cf_die "Installer lock directory must be owned by the current user with mode 0700: $lock_dir"
    if [[ -e "$lock_file" || -L "$lock_file" ]]; then
        [[ -f "$lock_file" && ! -L "$lock_file" ]] || cf_die "Installer lock must be a regular non-symlink file: $lock_file"
        meta="$(stat -c '%u:%a:%h' -- "$lock_file")" || cf_die "Cannot inspect installer lock: $lock_file"
        [[ "$meta" == "$(id -u):600:1" ]] || cf_die "Installer lock must be current-user-owned mode 0600 with one hard link: $lock_file (found $meta)"
    else
        (umask 077; set -o noclobber; : > "$lock_file") 2>/dev/null || {
            [[ -f "$lock_file" && ! -L "$lock_file" ]] || cf_die "Could not safely create installer lock: $lock_file"
        }
    fi
    exec {CF_LOCK_FD}>>"$lock_file" || cf_die "Cannot open installer lock: $lock_file"
    flock -n "$CF_LOCK_FD" || cf_die 'Another Cutefish installer/build/update/recovery operation is already running for this workspace.'
    export CF_LOCK_HELD=1 CF_LOCK_FD CF_GLOBAL_LOCK_FD
    cf_log "Acquired global user lock and workspace lock: $global_lock_file"
}

cf_load_saved_config() {
    local file="${CUTEFISH_STATE_DIR}/install.conf" key value
    [[ -f "$file" && ! -L "$file" ]] || return 0
    while IFS='=' read -r key value || [[ -n "${key:-}" ]]; do
        case "$key" in
            CUTEFISH_PROFILE)
                if [[ -z "$CF_ENV_PROFILE_SET" && "$value" =~ ^(core|full)$ ]]; then CUTEFISH_PROFILE="$value"; fi ;;
            JOBS)
                if [[ -z "$CF_ENV_JOBS_SET" && "$value" =~ ^[1-9][0-9]*$ ]]; then JOBS="$value"; fi ;;
            WITH_COMPUTER_USE)
                if [[ -z "$CF_ENV_COMPUTER_SET" && "$value" =~ ^[01]$ ]]; then WITH_COMPUTER_USE="$value"; fi ;;
            BUILD_TYPE)
                if [[ -z "$CF_ENV_BUILD_TYPE_SET" && "$value" =~ ^(Release|RelWithDebInfo|MinSizeRel|Debug)$ ]]; then BUILD_TYPE="$value"; fi ;;
        esac
    done < "$file"
}
cf_load_saved_config

cf_validate_config() {
    local cpu_count jobs_num
    [[ "$CUTEFISH_PROFILE" == full || "$CUTEFISH_PROFILE" == core ]] || cf_die "Invalid CUTEFISH_PROFILE: $CUTEFISH_PROFILE (use core or full)."
    [[ "$WITH_COMPUTER_USE" == 0 || "$WITH_COMPUTER_USE" == 1 ]] || cf_die 'WITH_COMPUTER_USE must be 0 or 1.'
    [[ "$JOBS" =~ ^[1-9][0-9]{0,2}$ ]] || cf_die "JOBS must be a positive integer from 1 to 999; received: $JOBS"
    jobs_num=$((10#$JOBS))
    cpu_count="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || printf '1')"
    [[ "$cpu_count" =~ ^[1-9][0-9]*$ ]] || cpu_count=1
    (( jobs_num <= cpu_count )) || cf_die "JOBS=$JOBS exceeds the ${cpu_count} CPU(s) visible to this system. Choose --jobs ${cpu_count} or fewer."
    [[ "$BUILD_TYPE" =~ ^(Release|RelWithDebInfo|MinSizeRel|Debug)$ ]] || cf_die "Unsupported BUILD_TYPE: $BUILD_TYPE"
    if [[ "$CUTEFISH_PROFILE" == core && "$WITH_COMPUTER_USE" == 1 ]]; then
        cf_die 'Computer Use is only supported by the full profile.'
    fi
}
cf_prepare_workspace() {
    local uid wd_real home_real dir_real mode entry marker
    local -a managed_dirs=()
    uid="$(id -u)"

    # Never follow a user-supplied final symlink and never chmod a directory
    # that may contain unrelated user data.
    [[ ! -L "$CUTEFISH_WORKDIR" ]] || cf_die "CUTEFISH_WORKDIR must not be a symlink: $CUTEFISH_WORKDIR"
    wd_real="$(realpath -m -- "$CUTEFISH_WORKDIR")" || cf_die "Cannot resolve workspace path: $CUTEFISH_WORKDIR"
    home_real="$(realpath -m -- "$HOME")" || cf_die "Cannot resolve home directory: $HOME"
    [[ "$wd_real" != / && "$wd_real" != "$home_real" ]] || cf_die 'CUTEFISH_WORKDIR must be a dedicated subdirectory, not / or your home directory.'
    case "$home_real/" in
        "$wd_real/"*) cf_die 'CUTEFISH_WORKDIR cannot be a parent of your home directory.' ;;
    esac

    CUTEFISH_WORKDIR="$wd_real"
    for entry in CUTEFISH_SOURCE_DIR CUTEFISH_BUILD_DIR CUTEFISH_STATE_DIR CUTEFISH_LOG_DIR CUTEFISH_TMP_DIR; do
        local supplied="${!entry}"
        [[ ! -L "$supplied" ]] || cf_die "$entry must not be a symlink: $supplied"
        dir_real="$(realpath -m -- "$supplied")" || cf_die "Cannot resolve $entry: $supplied"
        case "$dir_real" in
            "$wd_real"/*) ;;
            *) cf_die "$entry must remain inside CUTEFISH_WORKDIR: $dir_real" ;;
        esac
        # These subdirectories are direct children by design. This also
        # prevents a symlink hidden in an intermediate workspace component.
        [[ "$(dirname -- "$dir_real")" == "$wd_real" ]] || cf_die "$entry must be a direct child of CUTEFISH_WORKDIR: $dir_real"
        printf -v "$entry" '%s' "$dir_real"
        managed_dirs+=("$dir_real")
    done

    if [[ -e "$wd_real" ]]; then
        [[ -d "$wd_real" && ! -L "$wd_real" ]] || cf_die "Workspace must be a real directory: $wd_real"
        [[ "$(stat -c '%u' -- "$wd_real")" == "$uid" ]] || cf_die "Workspace is not owned by UID $uid: $wd_real"
        mode="$(stat -c '%a' -- "$wd_real")"
        [[ "$mode" == 700 ]] || cf_die "Workspace permissions must already be 0700 (found $mode): $wd_real. Review the path, then run: chmod 700 '$wd_real'"
    else
        local wd_parent
        wd_parent="$(dirname -- "$wd_real")"
        [[ -d "$wd_parent" ]] || mkdir -p -- "$wd_parent"
        mkdir -m 0700 -- "$wd_real"
    fi

    # Existing workspaces from earlier installer revisions are adopted only
    # when they contain known installer entries. Unknown user data is never
    # deleted, chmodded, or silently absorbed.
    marker="$wd_real/.cutefish-installer-workspace"
    if [[ -e "$marker" || -L "$marker" ]]; then
        [[ -f "$marker" && ! -L "$marker" && "$(stat -c '%u:%a' -- "$marker")" == "$uid:600" ]] || cf_die "Invalid workspace marker: $marker"
    else
        shopt -s nullglob dotglob
        for entry in "$wd_real"/*; do
            case "${entry##*/}" in
                upstream|build|state|logs|tmp|bin|ghostty-vt-bootstrap|ghostty-vt-installed.version|lzfse-bootstrap|lzfse-installed.version|.install-transaction.*) ;;
                *) cf_die "Workspace contains an unrecognized entry; refusing to adopt or modify it: $entry" ;;
            esac
        done
        shopt -u nullglob dotglob
        (umask 077; printf 'cutefish-cachyos-installer-workspace-v1\n' > "$marker")
        chmod 0600 -- "$marker"
    fi

    for dir_real in "${managed_dirs[@]}"; do
        if [[ -e "$dir_real" ]]; then
            [[ -d "$dir_real" && ! -L "$dir_real" ]] || cf_die "Workspace path must be a real directory: $dir_real"
            [[ "$(stat -c '%u' -- "$dir_real")" == "$uid" ]] || cf_die "Workspace directory is not owned by UID $uid: $dir_real"
            mode="$(stat -c '%a' -- "$dir_real")"
            [[ "$mode" == 700 ]] || cf_die "Workspace directory permissions must already be 0700 (found $mode): $dir_real"
        else
            mkdir -m 0700 -- "$dir_real"
        fi
    done

    for dir_real in "$CUTEFISH_STATE_DIR/manifests" "$CUTEFISH_STATE_DIR/locks"; do
        if [[ -e "$dir_real" ]]; then
            [[ -d "$dir_real" && ! -L "$dir_real" ]] || cf_die "State subdirectory must be a real directory: $dir_real"
            [[ "$(stat -c '%u' -- "$dir_real")" == "$uid" ]] || cf_die "State subdirectory is not owned by UID $uid: $dir_real"
            mode="$(stat -c '%a' -- "$dir_real")"
            [[ "$mode" == 700 ]] || cf_die "State subdirectory permissions must already be 0700 (found $mode): $dir_real"
        else
            mkdir -m 0700 -- "$dir_real"
        fi
    done
}
cf_save_config() {
    local tmp file="${CUTEFISH_STATE_DIR}/install.conf"
    tmp="$(mktemp "${CUTEFISH_STATE_DIR}/.install.conf.XXXXXX")"
    {
        printf 'CUTEFISH_PROFILE=%s\n' "$CUTEFISH_PROFILE"
        printf 'JOBS=%s\n' "$JOBS"
        printf 'WITH_COMPUTER_USE=%s\n' "$WITH_COMPUTER_USE"
        printf 'BUILD_TYPE=%s\n' "$BUILD_TYPE"
    } > "$tmp"
    chmod 0600 "$tmp"
    mv -f -- "$tmp" "$file"
}

cf_init_log() {
    local name="$1" stamp
    stamp="$(date '+%Y%m%d-%H%M%S')"
    export CF_LOG_FILE="${CUTEFISH_LOG_DIR}/${name}-${stamp}.log"
    touch "$CF_LOG_FILE"
    chmod 0600 "$CF_LOG_FILE"
    exec > >(tee -a "$CF_LOG_FILE") 2>&1
    cf_log "Log: $CF_LOG_FILE"
}
cf_on_error() {
    local status=$? line=${1:-unknown}
    cf_error "Command failed (exit ${status}) at line ${line}. Log: ${CF_LOG_FILE:-not initialized}"
    exit "$status"
}
cf_trap_errors() { trap 'cf_on_error "$LINENO"' ERR; }

cf_check_arch_linux() {
    [[ -r /etc/os-release ]] || cf_die '/etc/os-release is missing; cannot identify the distribution.'
    # shellcheck disable=SC1091
    source /etc/os-release
    local like="${ID_LIKE:-}"
    [[ "${ID:-}" == arch || "${ID:-}" == cachyos || " $like " == *' arch '* ]] || \
        cf_die "This project targets CachyOS/Arch Linux. Detected: ${PRETTY_NAME:-unknown}."
    cf_have pacman || cf_die 'pacman is required.'
    cf_have systemctl || cf_die 'systemd/systemctl is required.'
}
cf_supported_arch() {
    [[ "$(uname -m)" == x86_64 ]] || cf_die "Unsupported architecture: $(uname -m). The tested package mapping targets x86_64."
}
cf_print_env() {
    local mem='unknown'
    [[ -r /proc/meminfo ]] && mem="$(awk '/^MemTotal:/ {printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
    mem="$(awk -v kb="$(cf_effective_memory_kib)" 'BEGIN {if (kb > 0) printf "%.1f GiB effective memory", kb/1048576; else printf "unknown effective memory"}')"
    cf_log "Distribution: $(. /etc/os-release; printf '%s' "${PRETTY_NAME:-unknown}")"
    cf_log "Architecture: $(uname -m) | $mem"
    cf_log "Profile: $CUTEFISH_PROFILE | Jobs: $JOBS | Computer Use: $WITH_COMPUTER_USE | Build type: $BUILD_TYPE"
    cf_log "Workspace: $CUTEFISH_WORKDIR"
}

cf_marker_path() { printf '%s/%s.fingerprint' "$CUTEFISH_STATE_DIR" "$1"; }
cf_manifest_path() { printf '%s/manifests/%s.install_manifest.txt' "$CUTEFISH_STATE_DIR" "$1"; }
cf_current_manifest_path() { printf '%s/manifests/%s.current_manifest.txt' "$CUTEFISH_STATE_DIR" "$1"; }
cf_legacy_manifest_path() { printf '%s/%s.install_manifest.txt' "$CUTEFISH_STATE_DIR" "$1"; }
cf_repo_path() { printf '%s/%s' "$CUTEFISH_SOURCE_DIR" "$1"; }
cf_build_path() { printf '%s/%s' "$CUTEFISH_BUILD_DIR" "$1"; }
cf_write_fingerprint() {
    local repo="$1" fingerprint="$2" tmp
    tmp="$(mktemp "${CUTEFISH_STATE_DIR}/.${repo}.fingerprint.XXXXXX")"
    printf '%s\n' "$fingerprint" > "$tmp"
    chmod 0600 "$tmp"
    mv -f -- "$tmp" "$(cf_marker_path "$repo")"
}
cf_fingerprint_matches() {
    local repo="$1" fingerprint="$2" marker
    marker="$(cf_marker_path "$repo")"
    [[ -f "$marker" && ! -L "$marker" ]] && [[ "$(<"$marker")" == "$fingerprint" ]]
}
cf_read_list() {
    local file="$1"
    [[ -f "$file" ]] || cf_die "Missing list file: $file"
    awk '!/^[[:space:]]*(#|$)/ { sub(/[[:space:]]+#.*/, ""); if (NF) print $1 }' "$file"
}
