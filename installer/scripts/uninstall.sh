#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/safety.sh"

PURGE_ETC=0
ASSUME_YES=0
DRY_RUN=0
TRUST_LEGACY=0
while (($#)); do
    case "$1" in
        --purge-etc) PURGE_ETC=1; shift ;;
        --yes|-y) ASSUME_YES=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --trust-legacy-manifests) TRUST_LEGACY=1; shift ;;
        --help|-h)
            printf 'Usage: ./uninstall.sh [--purge-etc] [--yes] [--dry-run] [--trust-legacy-manifests]\n'
            exit 0 ;;
        *) cf_die "Unknown uninstall option: $1" ;;
    esac
done

cf_require_nonroot
cf_prepare_workspace
cf_acquire_lock
cf_init_log uninstall
cf_check_arch_linux
cf_require_sudo

cf_warn 'New-format installs are removed only when file contents still match the installer ownership ledger.'
cf_warn 'Pacman-owned files and files modified after installation are always preserved.'
cf_warn 'Legacy installs without a content ledger are preserved unless --trust-legacy-manifests is explicitly supplied.'
cf_warn 'Pacman dependencies, upstream checkouts, build logs, the greeter account and rollback snapshot are retained.'
if (( PURGE_ETC )); then cf_warn '--purge-etc is active: manifest-tracked /etc files may be removed.'; fi
if (( ! ASSUME_YES )); then
    read -r -p 'Continue uninstall? [y/N] ' answer
    [[ "$answer" =~ ^[Yy]$ ]] || { cf_log 'Uninstall cancelled.'; exit 0; }
fi

if (( ! DRY_RUN )); then
    dm_snapshot=/var/lib/cutefish-cachyos-installer/display-manager.before-cutefish
    dm_alias=/etc/systemd/system/display-manager.service
    cutefish_is_target=0
    if [[ -L "$dm_alias" ]] && [[ "$(basename -- "$(readlink -f -- "$dm_alias" 2>/dev/null || true)")" == cutefish-dm.service ]]; then
        cutefish_is_target=1
    fi
    if sudo test -f "$dm_snapshot" || (( cutefish_is_target )) || \
       systemctl is-enabled cutefish-dm.service >/dev/null 2>&1 || \
       systemctl is-active --quiet cutefish-dm.service 2>/dev/null; then
        cf_log 'Restoring the display-manager state before removing installed desktop files.'
        "$SCRIPT_DIR/rollback.sh" --no-start
    else
        cf_log 'No Cutefish display-manager transition was recorded or active; preserving the current default target and display manager.'
    fi
else
    cf_log '[DRY-RUN] Display-manager rollback is skipped.'
fi

removed=0
skipped=0
process_owned_ledger() {
    local ledger="$1" path expected extra actual allow_etc=0
    local -A seen=()
    sudo test -f "$ledger" && ! sudo test -L "$ledger" || return 0
    ledger_meta="$(stat -c '%u:%a' -- "$ledger")" || cf_die "Cannot inspect ownership ledger: $ledger"
    [[ "$ledger_meta" == "$(id -u):600" ]] || cf_die "Ownership ledger must be current-user-owned mode 0600: $ledger"
    ledger_copy="$(mktemp)"
    cat -- "$ledger" > "$ledger_copy" || { rm -f -- "$ledger_copy"; cf_die "Could not read ownership ledger: $ledger"; }
    # Validate the complete ledger before deleting anything. A corrupt late
    # entry must not cause a partially completed uninstall.
    while IFS=$'\t' read -r path expected extra || [[ -n "${path:-}" ]]; do
        [[ -n "${path:-}" && -z "${extra:-}" && "$expected" =~ ^[FL]:[0-9a-f]{64}$ ]] || {
            rm -f -- "$ledger_copy"
            cf_die "Malformed content-ownership entry in $ledger"
        }
        [[ -z "${seen[$path]+x}" ]] || { rm -f -- "$ledger_copy"; cf_die "Duplicate content-ownership path in $ledger: $path"; }
        seen["$path"]=1
        cf_validate_system_path "$path" 1 || { rm -f -- "$ledger_copy"; cf_die "Unsafe content-ownership path in $ledger: $path"; }
    done < "$ledger_copy"
    seen=()
    while IFS=$'\t' read -r path expected extra || [[ -n "${path:-}" ]]; do
        if [[ "$path" == /etc/* ]]; then
            if (( ! PURGE_ETC )); then cf_warn "Preserving configuration file (use --purge-etc): $path"; ((skipped+=1)); continue; fi
            allow_etc=1
        else allow_etc=0; fi
        if ! cf_validate_system_path "$path" "$allow_etc"; then cf_warn "Refusing unsafe ownership-ledger path: $path"; ((skipped+=1)); continue; fi
        if [[ ! -e "$path" && ! -L "$path" ]]; then continue; fi
        if cf_path_is_pacman_owned "$path"; then cf_warn "Preserving pacman-owned path: $path"; ((skipped+=1)); continue; fi
        actual="$(cf_path_fingerprint "$path" 1 2>/dev/null || true)"
        if [[ "$actual" != "$expected" ]]; then
            cf_warn "Preserving file changed since installation (fingerprint differs): $path"
            ((skipped+=1))
            continue
        fi
        if (( DRY_RUN )); then printf '  [DRY-RUN] Would remove verified installer-owned file %s\n' "$path"
        else sudo rm -f -- "$path"; ((removed+=1)); fi
    done < "$ledger_copy"
    rm -f -- "$ledger_copy"
}

process_legacy_manifest() {
    local manifest="$1" path allow_etc=0
    [[ -f "$manifest" && ! -L "$manifest" ]] || return 0
    cf_log "Processing legacy path-only manifest: $manifest"
    local -A seen_legacy=()
    # Validate every legacy entry before applying the explicitly requested
    # path-only deletion policy.
    while IFS= read -r path || [[ -n "$path" ]]; do
        [[ -n "$path" ]] || continue
        [[ -z "${seen_legacy[$path]+x}" ]] || cf_die "Duplicate path in legacy manifest $manifest: $path"
        seen_legacy["$path"]=1
        allow_etc=0; [[ "$path" == /etc/* ]] && allow_etc=1
        cf_validate_system_path "$path" "$allow_etc" || cf_die "Unsafe path in legacy manifest $manifest: $path"
    done < "$manifest"
    seen_legacy=()
    while IFS= read -r path || [[ -n "$path" ]]; do
        [[ -n "$path" ]] || continue
        if [[ "$path" == /etc/* ]]; then
            if (( ! PURGE_ETC )); then cf_warn "Preserving legacy configuration file: $path"; ((skipped+=1)); continue; fi
            allow_etc=1
        else allow_etc=0; fi
        if ! cf_validate_system_path "$path" "$allow_etc"; then cf_warn "Refusing unsafe legacy manifest path: $path"; ((skipped+=1)); continue; fi
        if [[ ! -e "$path" && ! -L "$path" ]]; then continue; fi
        if (( ledger_exists )) && awk -F '\t' -v p="$path" '$1 == p { found=1 } END { exit !found }' "$ownership_ledger"; then
            cf_warn "Path is already tracked by the content ledger; not using the legacy override: $path"
            ((skipped+=1))
            continue
        fi
        if cf_path_is_pacman_owned "$path"; then cf_warn "Preserving pacman-owned path: $path"; ((skipped+=1)); continue; fi
        if (( DRY_RUN )); then printf '  [DRY-RUN] Would remove legacy-tracked file %s\n' "$path"
        else sudo rm -f -- "$path"; ((removed+=1)); fi
    done < "$manifest"
}

ownership_ledger="$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
ledger_exists=0
if [[ -f "$ownership_ledger" && ! -L "$ownership_ledger" ]]; then
    ledger_exists=1
    process_owned_ledger "$ownership_ledger"
else
    cf_warn 'No content-ownership ledger exists; legacy installed files will be preserved by default.'
fi

if (( TRUST_LEGACY )); then
    shopt -s nullglob
    # Only durable installer state manifests are historical ownership evidence.
    # Live CMake build manifests can describe files that were never installed.
    manifests=("$CUTEFISH_STATE_DIR"/manifests/*.install_manifest.txt "$CUTEFISH_STATE_DIR"/*.install_manifest.txt)
    for manifest in "${manifests[@]}"; do process_legacy_manifest "$manifest"; done
fi

if (( ! DRY_RUN )); then
    sudo systemctl daemon-reload
    sudo ldconfig 2>/dev/null || true
fi
cf_log "Uninstall finished. Removed: $removed | preserved/skipped: $skipped"
cf_warn "Review the remaining state/workspace before deleting it manually: $CUTEFISH_WORKDIR and /var/lib/cutefish-cachyos-installer."
