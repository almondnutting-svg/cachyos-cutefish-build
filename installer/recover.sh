#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/lib/safety.sh"

ASSUME_YES=0
DRY_RUN=0
while (($#)); do
    case "$1" in
        --yes|-y) ASSUME_YES=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h)
            printf 'Usage: ./recover.sh [--dry-run] [--yes]\n'
            exit 0 ;;
        *) cf_die "Unknown recovery option: $1" ;;
    esac
done

cf_require_nonroot
cf_prepare_workspace
cf_acquire_lock
cf_init_log recover
cf_check_arch_linux
cf_require_sudo

transactions=()
# New transactions are root-owned under /var/lib, outside the user-writable
# source/build workspace. Continue to discover the old 0.1.0-0.1.2 location
# for in-place migration and recovery.
if sudo test -e "$CF_TRANSACTION_STATE_ROOT" || sudo test -L "$CF_TRANSACTION_STATE_ROOT"; then
    sudo test -d "$CF_TRANSACTION_STATE_ROOT" && ! sudo test -L "$CF_TRANSACTION_STATE_ROOT" || cf_die "Unsafe privileged transaction state path: $CF_TRANSACTION_STATE_ROOT"
    state_meta="$(sudo stat -c '%u:%a' -- "$CF_TRANSACTION_STATE_ROOT")" || cf_die 'Could not inspect privileged transaction state directory.'
    [[ "$state_meta" == 0:700 ]] || cf_die "Privileged transaction state directory must be root-owned mode 0700: $CF_TRANSACTION_STATE_ROOT"
fi
if sudo test -e "$CF_TRANSACTION_ROOT" || sudo test -L "$CF_TRANSACTION_ROOT"; then
    sudo test -d "$CF_TRANSACTION_ROOT" && ! sudo test -L "$CF_TRANSACTION_ROOT" || cf_die "Unsafe privileged transaction directory: $CF_TRANSACTION_ROOT"
    transaction_meta="$(sudo stat -c '%u:%a' -- "$CF_TRANSACTION_ROOT")" || cf_die 'Could not inspect privileged transaction directory.'
    [[ "$transaction_meta" == 0:700 ]] || cf_die "Privileged transaction directory must be root-owned mode 0700: $CF_TRANSACTION_ROOT"
    while IFS= read -r -d '' txn; do transactions+=("$txn"); done < <(
        sudo find "$CF_TRANSACTION_ROOT" -mindepth 1 -maxdepth 1 -type d -name '.install-transaction.*' -print0 2>/dev/null
    )
fi
while IFS= read -r -d '' txn; do transactions+=("$txn"); done < <(
    sudo find "$CUTEFISH_WORKDIR" -mindepth 1 -maxdepth 1 -type d -name '.install-transaction.*' -print0 2>/dev/null
)
if (( ${#transactions[@]} == 0 )); then
    cf_log 'No interrupted install transactions were found.'
    exit 0
fi

cf_warn 'Recovery will undo component file replacements recorded by an interrupted staged installation.'
if (( ! ASSUME_YES && ! DRY_RUN )); then
    read -r -p 'Continue recovery? [y/N] ' answer
    [[ "$answer" =~ ^[Yy]$ ]] || { cf_log 'Recovery cancelled.'; exit 0; }
fi

for txn in "${transactions[@]}"; do
    sudo test -d "$txn" && ! sudo test -L "$txn" || cf_die "Invalid transaction path; refusing: $txn"
    txn_meta="$(sudo stat -c '%u:%a' -- "$txn")" || cf_die "Cannot inspect transaction directory: $txn"
    case "$txn" in
        "$CF_TRANSACTION_ROOT"/.install-transaction.*)
            [[ "$txn_meta" == 0:700 ]] || cf_die "Protected transaction must be root-owned mode 0700: $txn" ;;
        "$CUTEFISH_WORKDIR"/.install-transaction.*)
            [[ "$txn_meta" == "0:700" || "$txn_meta" == "$(id -u):700" ]] || cf_die "Legacy workspace transaction has unsafe ownership/mode: $txn" ;;
        *) cf_die "Transaction path is outside the two recognized transaction stores: $txn" ;;
    esac
    journal="$txn/transaction.tsv"
    if ! sudo test -f "$journal" || sudo test -L "$journal"; then
        cf_warn "Transaction has no usable journal: $txn"
        if (( DRY_RUN )); then
            if [[ -z "$(sudo find "$txn" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
                cf_log "[DRY-RUN] Empty transaction directory could be removed: $txn"
            else
                cf_warn "Non-empty transaction without a valid journal will be preserved for manual inspection: $txn"
            fi
        elif cf_remove_empty_transaction_dir "$txn"; then
            cf_log "Removed empty transaction directory with no journal: $txn"
        else
            cf_warn "Preserving non-empty transaction directory without a valid journal; no data was deleted: $txn"
        fi
        continue
    fi
    journal_meta="$(sudo stat -c '%u:%a' -- "$journal")" || cf_die "Cannot inspect recovery journal: $journal"
    [[ "$journal_meta" == 0:600 ]] || cf_die "Recovery journal must be root-owned mode 0600: $journal"

    # A committed transaction means every destination was verified after the
    # staged install. It is safe to clean leftover backup data, never to undo it.
    if sudo test -f "$txn/COMMITTED" && ! sudo test -L "$txn/COMMITTED"; then
        committed_meta="$(sudo stat -c '%u:%a' -- "$txn/COMMITTED")" || cf_die "Cannot inspect commit marker: $txn/COMMITTED"
        [[ "$committed_meta" == 0:600 ]] || cf_die "Commit marker must be root-owned mode 0600: $txn/COMMITTED"
        if (( DRY_RUN )); then
            cf_log "[DRY-RUN] Transaction is committed; would only clean leftover backups: $txn"
        else
            sudo rm -rf -- "$txn" || cf_die "Could not clean committed transaction: $txn"
            cf_log "Cleaned committed transaction without reverting installed files: $txn"
        fi
        continue
    fi

    journal_copy="$(mktemp)"
    if ! sudo cat -- "$journal" | tee "$journal_copy" >/dev/null; then
        rm -f -- "$journal_copy"
        cf_die "Could not read recovery journal: $journal"
    fi
    mapfile -t entries < "$journal_copy"
    rm -f -- "$journal_copy"

    # Validate every journal record and every required backup before touching
    # the system. A malformed late entry must not cause a partial recovery.
    declare -A seen_paths=()
    for entry in "${entries[@]}"; do
        IFS=$'\t' read -r action path expected_fingerprint extra <<< "$entry"
        [[ -n "$entry" && -z "${extra:-}" ]] || cf_die "Malformed recovery journal line in $journal"
        [[ "$action" == OLD || "$action" == NEW ]] || cf_die "Unknown recovery journal operation in $journal: $action"
        [[ -z "${seen_paths[$path]+x}" ]] || cf_die "Duplicate recovery path in $journal: $path"
        seen_paths["$path"]=1
        cf_validate_system_path "$path" 0 || cf_die "Unsafe path in recovery journal: $path"
        if [[ -n "${expected_fingerprint:-}" ]]; then
            [[ "$expected_fingerprint" =~ ^[FL]:[0-9a-f]{64}$ ]] || cf_die "Invalid expected fingerprint in recovery journal for $path"
        fi
        if [[ "$action" == OLD ]]; then
            previous="$txn/previous$path"
            if ! sudo test -e "$previous" && ! sudo test -L "$previous"; then
                cf_die "Backup for pre-existing file is missing: $previous"
            fi
            previous_parent="$(dirname -- "$previous")"
            previous_parent_real="$(sudo realpath -m -- "$previous_parent" 2>/dev/null)" || cf_die "Cannot resolve backup parent: $previous_parent"
            [[ "$previous_parent_real" == "$previous_parent" ]] || cf_die "Backup parent contains a symlink or redirected path: $previous_parent"
            previous_parent_meta="$(sudo stat -c '%u:%a' -- "$previous_parent" 2>/dev/null)" || cf_die "Cannot inspect backup parent: $previous_parent"
            [[ "$previous_parent_meta" == 0:700 ]] && sudo test -d "$previous_parent" && ! sudo test -L "$previous_parent" || cf_die "Backup parent must be a real root-owned mode-0700 directory: $previous_parent"
            previous_file_meta="$(sudo stat -c '%u' -- "$previous" 2>/dev/null)" || cf_die "Cannot inspect backup file: $previous"
            [[ "$previous_file_meta" == 0 ]] && { sudo test -f "$previous" || sudo test -L "$previous"; } || cf_die "Backup must be a root-owned regular file or symlink: $previous"
        fi
    done
    unset seen_paths

    ownership_present=0
    ownership_absent=0
    if sudo test -e "$txn/OWNERSHIP_PRESENT" || sudo test -e "$txn/OWNERSHIP_ABSENT"; then
        if sudo test -f "$txn/OWNERSHIP_PRESENT" && ! sudo test -L "$txn/OWNERSHIP_PRESENT"; then
            [[ "$(sudo stat -c '%u:%a' -- "$txn/OWNERSHIP_PRESENT")" == 0:600 ]] || cf_die "Invalid ownership snapshot marker: $txn/OWNERSHIP_PRESENT"
            ownership_present=1
        fi
        if sudo test -f "$txn/OWNERSHIP_ABSENT" && ! sudo test -L "$txn/OWNERSHIP_ABSENT"; then
            [[ "$(sudo stat -c '%u:%a' -- "$txn/OWNERSHIP_ABSENT")" == 0:600 ]] || cf_die "Invalid ownership snapshot marker: $txn/OWNERSHIP_ABSENT"
            ownership_absent=1
        fi
        (( ownership_present + ownership_absent == 1 )) || cf_die "Conflicting ownership snapshot markers in $txn"
        if (( ownership_present )); then
            sudo test -f "$txn/ownership.before.tsv" && ! sudo test -L "$txn/ownership.before.tsv" || cf_die "Ownership ledger backup missing: $txn/ownership.before.tsv"
            [[ "$(sudo stat -c '%u:%a' -- "$txn/ownership.before.tsv")" == 0:600 ]] || cf_die "Invalid ownership ledger backup: $txn/ownership.before.tsv"
        fi
    fi

    cf_log "Recovering ${#entries[@]} recorded operation(s) from $txn"
    preserve_transaction=0
    recovery_failed=0
    for ((i=${#entries[@]}-1; i>=0; i--)); do
        IFS=$'\t' read -r action path expected_fingerprint <<< "${entries[i]}"
        if [[ -e "$path" || -L "$path" ]] && cf_path_is_pacman_owned "$path"; then
            cf_warn "Preserving newly package-owned path; backup/journal will be retained for manual review: $path"
            preserve_transaction=1
            continue
        fi

        if [[ -z "${expected_fingerprint:-}" ]] && cf_legacy_recovery_entry_is_ambiguous "$action" "$path" "$txn/previous$path"; then
            cf_warn "Legacy recovery entry has no staged fingerprint and the destination is present; preserving it and retaining the journal for manual review: $path"
            preserve_transaction=1
            continue
        fi

        current_fingerprint=''
        if [[ -e "$path" || -L "$path" ]]; then
            current_fingerprint="$(cf_path_fingerprint "$path" 1 2>/dev/null || true)"
            if [[ -n "${expected_fingerprint:-}" && "$current_fingerprint" != "$expected_fingerprint" ]]; then
                if [[ "$action" == OLD ]]; then
                    previous="$txn/previous$path"
                    backup_fingerprint="$(cf_path_fingerprint "$previous" 1 2>/dev/null || true)"
                    if [[ -n "$backup_fingerprint" && "$current_fingerprint" == "$backup_fingerprint" ]]; then
                        cf_log "Original file is still in place; no rollback write needed: $path"
                        continue
                    fi
                fi
                cf_warn "Preserving a path whose current content differs from the recorded staged file; manual review required: $path"
                preserve_transaction=1
                continue
            fi
        fi

        if (( DRY_RUN )); then
            printf '  [DRY-RUN] %s %s\n' "$action" "$path"
            continue
        fi
        if [[ "$action" == OLD ]]; then
            previous="$txn/previous$path"
            parent="$(dirname -- "$path")"
            tree_root=/usr
            [[ "$parent" == /etc || "$parent" == /etc/* ]] && tree_root=/etc
            cf_sudo_ensure_dir_tree "$parent" "$tree_root" || { cf_warn "Could not create destination directory: $parent"; recovery_failed=1; continue; }
            tmpdir="$(sudo mktemp -d -p "$parent" .cutefish-recovery.XXXXXX)" || {
                cf_warn "Could not create atomic recovery directory beside $path"
                recovery_failed=1
                continue
            }
            if ! sudo cp -a -- "$previous" "$tmpdir/item" || ! sudo rm -f -- "$path" || ! sudo mv -Tf -- "$tmpdir/item" "$path"; then
                cf_warn "Could not restore previous file: $path (backup remains at $previous)"
                recovery_failed=1
                sudo rm -rf -- "$tmpdir" || true
                continue
            fi
            sudo rmdir -- "$tmpdir" 2>/dev/null || true
        else
            if [[ -e "$path" || -L "$path" ]] && ! sudo rm -f -- "$path"; then
                cf_warn "Could not remove newly created file: $path"
                recovery_failed=1
            fi
        fi
    done

    if (( ! DRY_RUN && ! recovery_failed && ! preserve_transaction )); then
        if ! cf_restore_ownership_ledger "$txn"; then
            cf_warn "Could not restore ownership ledger from $txn; retaining transaction for manual recovery."
            recovery_failed=1
        fi
    fi

    if (( ! DRY_RUN && ! recovery_failed && ! preserve_transaction )); then
        sudo rm -rf -- "$txn"
        cf_log "Recovered and removed transaction journal: $txn"
    elif (( ! DRY_RUN )); then
        cf_warn "Keeping transaction journal and backups for manual review: $txn"
    fi
done

if (( DRY_RUN )); then
    cf_log 'Dry-run completed; no files were changed.'
else
    sudo ldconfig 2>/dev/null || true
    cf_log 'Recovery completed. Review logs and resolve retained transactions before retrying the build.'
fi
