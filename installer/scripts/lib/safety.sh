#!/usr/bin/env bash
# Path, staging/install transaction and systemd snapshot validation helpers.

cf_path_has_dotdot() {
    local path="$1" part
    local -a parts=()
    IFS='/' read -r -a parts <<< "$path"
    for part in "${parts[@]}"; do
        [[ "$part" == '..' || "$part" == '.' ]] && return 0
    done
    return 1
}

# Validate a system file path without dereferencing the final component. This
# permits replacing/removing a symlink itself while rejecting traversal and
# parent symlinks that escape the approved tree.
cf_validate_system_path() {
    local path="$1" allow_etc="${2:-0}" root parent base resolved
    [[ "$path" == /* && "$path" != *$'\n'* && "$path" != *$'\r'* && "$path" != *$'\t'* ]] || return 1
    cf_path_has_dotdot "$path" && return 1
    [[ "$path" != *//* ]] || return 1
    base="${path##*/}"
    [[ -n "$base" && "$base" != '.' && "$base" != '..' ]] || return 1
    case "$path" in
        /usr/*) root=/usr ;;
        /etc/*)
            [[ "$allow_etc" == 1 ]] || return 1
            root=/etc ;;
        *) return 1 ;;
    esac
    parent="${path%/*}"
    [[ -n "$parent" ]] || return 1
    resolved="$(realpath -m -- "$parent" 2>/dev/null)" || return 1
    case "$root:$resolved" in
        /usr:/usr|/usr:/usr/*|/etc:/etc|/etc:/etc/*) return 0 ;;
        *) return 1 ;;
    esac
}

# Create missing public directory components one at a time. `mkdir -p -m`
# applies the requested mode only to the final component; intermediate
# components inherit the process umask (077 in this installer), which would
# make new /usr directories inaccessible to ordinary users. Never chmod an
# existing directory: package/system directory modes must remain untouched.
cf_sudo_ensure_dir_tree() {
    local dir="$1" root="${2:-/usr}" relative current part resolved mode
    local -a parts=()
    case "$dir" in
        "$root") relative='' ;;
        "$root"/*) relative="${dir#"$root"/}" ;;
        *) cf_error "Directory is outside the approved root ($root): $dir"; return 1 ;;
    esac
    sudo test -d "$root" || { cf_error "Approved directory root does not exist: $root"; return 1; }
    current="$root"
    [[ -n "$relative" ]] || return 0
    IFS='/' read -r -a parts <<< "$relative"
    for part in "${parts[@]}"; do
        [[ -n "$part" && "$part" != . && "$part" != .. ]] || {
            cf_error "Unsafe directory component in path: $dir"
            return 1
        }
        current="${current%/}/$part"
        if sudo test -L "$current"; then
            resolved="$(sudo realpath -m -- "$current" 2>/dev/null)" || return 1
            case "$resolved" in
                "$root"|"$root"/*) ;;
                *) cf_error "Directory symlink escapes approved root: $current -> $resolved"; return 1 ;;
            esac
            sudo test -d "$current" || { cf_error "Directory symlink is dangling or not a directory: $current"; return 1; }
        elif sudo test -d "$current"; then
            :
        elif sudo test -e "$current"; then
            cf_error "A non-directory blocks the required path: $current"
            return 1
        else
            sudo mkdir -m 0755 -- "$current" || { cf_error "Could not create public directory: $current"; return 1; }
            mode="$(sudo stat -c '%a' -- "$current" 2>/dev/null)" || return 1
            [[ "$mode" == 755 ]] || { cf_error "New directory has unexpected permissions ($mode): $current"; return 1; }
        fi
    done
}


# Privileged journals/backups must live outside the user-writable build
# workspace. The root-owned parent prevents a regular-user process from
# renaming or replacing backup paths while sudo recovery/install uses them.
CF_TRANSACTION_STATE_ROOT=/var/lib/cutefish-cachyos-installer
CF_TRANSACTION_ROOT=/var/lib/cutefish-cachyos-installer/transactions

cf_ensure_transaction_root() {
    local dir meta
    for dir in "$CF_TRANSACTION_STATE_ROOT" "$CF_TRANSACTION_ROOT"; do
        if sudo test -L "$dir" || { sudo test -e "$dir" && ! sudo test -d "$dir"; }; then
            cf_error "Privileged transaction path is not a real directory: $dir"
            return 1
        fi
        if ! sudo test -d "$dir"; then
            sudo install -d -o root -g root -m 0700 -- "$dir" || {
                cf_error "Could not create root-owned transaction directory: $dir"
                return 1
            }
        fi
        meta="$(sudo stat -c '%u:%a' -- "$dir" 2>/dev/null)" || return 1
        [[ "$meta" == 0:700 ]] || {
            cf_error "Transaction directory must be root-owned mode 0700: $dir (found $meta)"
            return 1
        }
    done
}

# A destination can be replaced only when it was previously recorded by this
# installer. Unowned pre-existing files are user/system data: refusing them is
# safer than overwriting them and later deleting them during uninstall.
cf_installer_owns_path() {
    local path="$1" manifest ledger old_path old_fp extra actual
    ledger="$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
    if [[ -f "$ledger" && ! -L "$ledger" ]]; then
        while IFS=$'\t' read -r old_path old_fp extra || [[ -n "${old_path:-}" ]]; do
            [[ "$old_path" == "$path" ]] || continue
            [[ -z "${extra:-}" && "$old_fp" =~ ^[FL]:[0-9a-f]{64}$ ]] || return 1
            actual="$(cf_path_fingerprint "$path" 2>/dev/null || true)"
            [[ "$actual" == "$old_fp" ]] && return 0
            cf_warn "Refusing to overwrite a previously installed file modified since installation: $path"
            return 1
        done < "$ledger"
    fi

    local -a manifests=()
    shopt -s nullglob
    manifests+=("$CUTEFISH_STATE_DIR"/manifests/*.install_manifest.txt)
    manifests+=("$CUTEFISH_STATE_DIR"/manifests/*.current_manifest.txt)
    manifests+=("$CUTEFISH_STATE_DIR"/*.install_manifest.txt)
    # Never treat live CMake build manifests as historical ownership evidence:
    # CMake rewrites them for the current build before collision validation.
    # Previous installer releases store their durable manifests under state/.
    for manifest in "${manifests[@]}"; do
        [[ -f "$manifest" && ! -L "$manifest" ]] || continue
        if grep -Fxq -- "$path" "$manifest"; then
            # Path is in an older path-only manifest and not yet fingerprinted
            # in owned-files.tsv. Permit replacement only with legacy opt-in.
            [[ "${CF_TRUST_LEGACY_MANIFESTS:-0}" == 1 ]] && return 0
            return 1
        fi
    done
    return 1
}

cf_validate_existing_destination() {
    local path="$1"
    [[ -e "$path" || -L "$path" ]] || return 0
    [[ ! -d "$path" || -L "$path" ]] || {
        cf_error "Refusing to replace a real directory with a staged file: $path"
        return 1
    }
    if cf_path_is_pacman_owned "$path"; then
        cf_error "Refusing to overwrite a pacman-owned file: $path"
        return 1
    fi
    if ! cf_installer_owns_path "$path"; then
        cf_error "Refusing to overwrite an existing unowned file (preserving it): $path"
        return 1
    fi
}

cf_path_is_pacman_owned() {
    local path="$1"
    pacman -Qo -- "$path" >/dev/null 2>&1
}


# Fingerprint only regular files and symlinks. The type prefix prevents a regular
# file and symlink with coincidentally identical payload text from being confused.
cf_path_fingerprint() {
    local path="$1" privileged="${2:-0}" target digest
    if [[ "$privileged" == 1 ]]; then
        if sudo test -L "$path"; then
            target="$(sudo readlink -- "$path")" || return 1
            digest="$(printf '%s' "$target" | sha256sum | awk '{print $1}')"
            printf 'L:%s' "$digest"
        elif sudo test -f "$path"; then
            digest="$(sudo sha256sum -- "$path" | awk '{print $1}')" || return 1
            [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
            printf 'F:%s' "$digest"
        else
            return 1
        fi
    elif [[ -L "$path" ]]; then
        target="$(readlink -- "$path")" || return 1
        digest="$(printf '%s' "$target" | sha256sum | awk '{print $1}')"
        printf 'L:%s' "$digest"
    elif [[ -f "$path" ]]; then
        digest="$(sha256sum -- "$path" | awk '{print $1}')" || return 1
        [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
        printf 'F:%s' "$digest"
    else
        return 1
    fi
}

# The ownership ledger protects files changed by the user after installation:
# uninstall removes a path only if its current bytes/link target still match.
cf_update_ownership_ledger() {
    local current_manifest="$1" ledger="${2:-$CUTEFISH_STATE_DIR/manifests/owned-files.tsv}"
    local tmp path fingerprint old_path old_fp extra
    local -A owned=()
    [[ -f "$current_manifest" && ! -L "$current_manifest" ]] || return 1
    if [[ -e "$ledger" || -L "$ledger" ]]; then
        [[ -f "$ledger" && ! -L "$ledger" && "$(stat -c '%u:%a' -- "$ledger")" == "$(id -u):600" ]] || {
            cf_error "Ownership ledger is not a regular mode-0600 file owned by this user: $ledger"
            return 1
        }
        while IFS=$'\t' read -r old_path old_fp extra || [[ -n "${old_path:-}" ]]; do
            [[ -n "${old_path:-}" && -z "${extra:-}" ]] || { cf_error 'Malformed ownership ledger entry.'; return 1; }
        if ! cf_validate_system_path "$old_path" 1; then
            cf_error "Unsafe path in ownership ledger: $old_path"
            return 1
        fi
            [[ "$old_fp" =~ ^[FL]:[0-9a-f]{64}$ ]] || { cf_error "Invalid fingerprint in ownership ledger for $old_path"; return 1; }
            owned["$old_path"]="$old_fp"
        done < "$ledger"
    fi
    while IFS= read -r path || [[ -n "$path" ]]; do
        [[ -n "$path" ]] || continue
        cf_validate_system_path "$path" 1 || { cf_error "Unsafe path in component manifest: $path"; return 1; }
        [[ -f "$path" || -L "$path" ]] || continue # CMake manifests may also list directories.
        fingerprint="$(cf_path_fingerprint "$path")" || { cf_error "Could not fingerprint installed file: $path"; return 1; }
        owned["$path"]="$fingerprint"
    done < "$current_manifest"
    tmp="$(mktemp "$(dirname -- "$ledger")/.owned-files.XXXXXX")" || return 1
    for path in "${!owned[@]}"; do printf '%s\t%s\n' "$path" "${owned[$path]}" >> "$tmp"; done
    if ! sort -t $'\t' -k1,1 -o "$tmp" -- "$tmp"; then rm -f -- "$tmp"; return 1; fi
    chmod 0600 -- "$tmp"
    mv -fT -- "$tmp" "$ledger"
}

cf_validate_stage() {
    local stage="$1" link target resolved entry top_dir
    local -a roots=() scan_roots=()
    local special has_root=0
    [[ -d "$stage" && ! -L "$stage" ]] || { cf_error "Invalid staging directory: $stage"; return 1; }
    while IFS= read -r -d '' entry; do roots+=("${entry##*/}"); done < <(find "$stage" -mindepth 1 -maxdepth 1 -print0)
    for entry in "${roots[@]}"; do
        case "$entry" in
            usr|etc)
                [[ -d "$stage/$entry" && ! -L "$stage/$entry" ]] || { cf_error "Staging output top-level $entry is not a real directory."; return 1; }
                scan_roots+=("$stage/$entry")
                has_root=1
                ;;
            *)
                cf_error "Staging output contains unexpected top-level path: $entry"
                return 1
                ;;
        esac
    done
    (( has_root )) || { cf_error 'Staging output does not contain /usr or /etc.'; return 1; }
    for top_dir in "${scan_roots[@]}"; do
        special="$(find "$top_dir" ! -type d ! -type f ! -type l -print -quit)"
        [[ -z "$special" ]] || { cf_error "Staging tree contains an unsupported special file: $special"; return 1; }

        while IFS= read -r -d '' link; do
            target="$(readlink -- "$link")" || return 1
            if [[ "$target" == /* ]]; then
                [[ "$target" == /usr/* || "$target" == /etc/* ]] || { cf_error "Absolute symlink escapes /usr and /etc: $link -> $target"; return 1; }
                resolved="$(realpath -m -- "$stage$target" 2>/dev/null)" || return 1
            else
                resolved="$(realpath -m -- "$(dirname -- "$link")/$target" 2>/dev/null)" || return 1
            fi
            case "$resolved" in
                "$stage/usr"|"$stage/usr"/*|"$stage/etc"|"$stage/etc"/*) ;;
                *) cf_error "Staged symlink escapes /usr and /etc: $link -> $target"; return 1 ;;
            esac
        done < <(find "$top_dir" -type l -print0)
    done
    return 0
}

cf_manifest_all_present() {
    local manifest="$1" path
    [[ -f "$manifest" && ! -L "$manifest" ]] || return 1
    while IFS= read -r path || [[ -n "$path" ]]; do
        [[ -n "$path" ]] || continue
        cf_validate_system_path "$path" 1 || return 1
        [[ -e "$path" || -L "$path" ]] || return 1
    done < "$manifest"
}

# Install a CMake DESTDIR stage without ever running upstream install scripts as
# root. All manifest entries are validated before mutation; each file is
# replaced atomically and previous unowned files are backed up for rollback.
cf_install_staged_manifest() {
    local stage="$1" manifest="$2" path source parent mode txn backup journal tmpdir tmpfile target
    local failed=0 i fingerprint ownership_ledger ownership_backup
    local -a touched_paths=()
    local -A had_existing=() seen_paths=()

    cf_validate_stage "$stage" || return 1
    [[ -s "$manifest" && ! -L "$manifest" ]] || { cf_error 'CMake install manifest is missing or empty.'; return 1; }

    # Validate the entire manifest and reject package-owned collisions before
    # changing anything in /usr. Directory entries are created as needed.
    while IFS= read -r path || [[ -n "$path" ]]; do
        [[ -n "$path" ]] || continue
        [[ -z "${seen_paths[$path]+x}" ]] || { cf_error "Duplicate install-manifest entry: $path"; return 1; }
        seen_paths["$path"]=1
        cf_validate_system_path "$path" 1 || { cf_error "Refusing unsafe install-manifest path: $path"; return 1; }
        source="$stage$path"
        [[ -e "$source" || -L "$source" ]] || { cf_error "Manifest entry is missing from staging tree: $path"; return 1; }
        [[ -f "$source" || -L "$source" || -d "$source" ]] || { cf_error "Unsupported staged file type: $path"; return 1; }
        [[ -d "$source" && ! -L "$source" ]] && continue
        if [[ -e "$path" || -L "$path" ]]; then
            cf_validate_existing_destination "$path" || return 1
        fi
    done < "$manifest"

    shopt -s nullglob
    local -a legacy_transactions=("${CUTEFISH_WORKDIR}"/.install-transaction.*)
    if (( ${#legacy_transactions[@]} )); then
        cf_error "A legacy interrupted install transaction exists: ${legacy_transactions[0]}. Run ./recover.sh before installing another component."
        return 1
    fi
    cf_ensure_transaction_root || return 1
    local protected_transaction
    protected_transaction="$(sudo find "$CF_TRANSACTION_ROOT" -mindepth 1 -maxdepth 1 -type d -name '.install-transaction.*' -print -quit 2>/dev/null)" || return 1
    if [[ -n "$protected_transaction" ]]; then
        cf_error "An interrupted privileged install transaction exists: $protected_transaction. Run ./recover.sh before installing another component."
        return 1
    fi
    txn="$(sudo mktemp -d -p "$CF_TRANSACTION_ROOT" ".install-transaction.$(id -u).XXXXXX")" || return 1
    [[ "$(sudo stat -c '%u:%a' -- "$txn" 2>/dev/null)" == 0:700 ]] || {
        cf_error 'Could not create a root-owned mode-0700 transaction directory.'
        return 1
    }
    backup="$txn/previous"
    journal="$txn/transaction.tsv"
    sudo install -o root -g root -m 0600 /dev/null "$journal"
    ownership_ledger="$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
    ownership_backup="$txn/ownership.before.tsv"
    if [[ -e "$ownership_ledger" || -L "$ownership_ledger" ]]; then
        [[ -f "$ownership_ledger" && ! -L "$ownership_ledger" && "$(stat -c '%u:%a' -- "$ownership_ledger")" == "$(id -u):600" ]] || {
            cf_error "Invalid pre-existing ownership ledger: $ownership_ledger"
            sudo rm -rf -- "$txn"
            return 1
        }
        sudo cp -- "$ownership_ledger" "$ownership_backup"
        sudo chown root:root -- "$ownership_backup"
        sudo chmod 0600 -- "$ownership_backup"
        sudo install -o root -g root -m 0600 /dev/null "$txn/OWNERSHIP_PRESENT"
    else
        sudo install -o root -g root -m 0600 /dev/null "$txn/OWNERSHIP_ABSENT"
    fi

    while IFS= read -r path || [[ -n "$path" ]]; do
        [[ -n "$path" ]] || continue
        source="$stage$path"
        [[ -d "$source" && ! -L "$source" ]] && continue
        parent="$(dirname -- "$path")"

        fingerprint="$(cf_path_fingerprint "$source")" || { cf_error "Could not fingerprint staged item: $path"; failed=1; break; }
        if [[ -e "$path" || -L "$path" ]]; then
            had_existing["$path"]=1
            if ! sudo install -d -o root -g root -m 0700 -- "$backup$parent" || \
               ! sudo cp -a -- "$path" "$backup$path"; then
                cf_error "Could not back up existing file before replacing: $path"
                failed=1
                break
            fi
            if ! printf 'OLD\t%s\t%s\n' "$path" "$fingerprint" | sudo tee -a -- "$journal" >/dev/null; then
                cf_error "Could not journal pre-existing destination: $path"
                failed=1
                break
            fi
        else
            had_existing["$path"]=0
            if ! printf 'NEW\t%s\t%s\n' "$path" "$fingerprint" | sudo tee -a -- "$journal" >/dev/null; then
                cf_error "Could not journal new destination: $path"
                failed=1
                break
            fi
        fi

        local tree_root=/usr
        [[ "$parent" == /etc || "$parent" == /etc/* ]] && tree_root=/etc
        if ! cf_sudo_ensure_dir_tree "$parent" "$tree_root"; then
            cf_error "Could not create destination directory: $parent"
            failed=1
            break
        fi
        tmpdir="$(sudo mktemp -d -p "$parent" .cutefish-install.XXXXXX 2>/dev/null)" || {
            cf_error "Could not create atomic temporary directory in $parent"
            failed=1
            break
        }
        tmpfile="$tmpdir/item"

        if [[ -L "$source" ]]; then
            target="$(readlink -- "$source")" || { sudo rm -rf -- "$tmpdir"; failed=1; break; }
            if ! sudo ln -s -- "$target" "$tmpfile"; then
                sudo rm -rf -- "$tmpdir"
                cf_error "Could not stage symlink for $path"
                failed=1
                break
            fi
        else
            mode="$(stat -c '%a' -- "$source")"
            [[ "$mode" =~ ^[0-7]{3,4}$ ]] || {
                sudo rm -rf -- "$tmpdir"
                cf_error "Invalid staged mode for $path: $mode"
                failed=1
                break
            }
            # Normalize all installed files to ordinary data/executable modes;
            # never propagate setuid/setgid or world-writable bits from source.
            if (( (8#$mode & 0111) != 0 )); then mode=0755; else mode=0644; fi
            if ! sudo install -o root -g root -m "$mode" -- "$source" "$tmpfile"; then
                sudo rm -rf -- "$tmpdir"
                cf_error "Could not stage file for $path"
                failed=1
                break
            fi
        fi

        if ! sudo mv -Tf -- "$tmpfile" "$path"; then
            sudo rm -rf -- "$tmpdir"
            cf_error "Atomic replacement failed for $path"
            failed=1
            break
        fi
        touched_paths+=("$path")
        sudo rmdir -- "$tmpdir" 2>/dev/null || true
    done < "$manifest"

    if (( ! failed )); then
        for path in "${touched_paths[@]}"; do
            if [[ ! -e "$path" && ! -L "$path" ]]; then
                cf_error "Installed file failed verification: $path"
                failed=1
                break
            fi
        done
    fi

    if (( ! failed )); then
        if ! cf_update_ownership_ledger "$manifest" "$ownership_ledger"; then
            cf_error 'Could not update the installed-file ownership ledger.'
            failed=1
        fi
    fi

    if (( ! failed )); then
        # A committed marker prevents later recovery from undoing a component
        # that was fully installed merely because backup cleanup was interrupted.
        if ! sudo install -o root -g root -m 0600 /dev/null "$txn/COMMITTED"; then
            cf_error 'Could not mark the completed component transaction as committed.'
            failed=1
        fi
    fi

    if (( failed )); then
        cf_error 'Rolling back this component install transaction.'
        local rollback_failed=0
        for ((i=${#touched_paths[@]}-1; i>=0; i--)); do
            path="${touched_paths[i]}"
            if [[ "${had_existing[$path]:-0}" == 1 ]]; then
                if ! sudo rm -f -- "$path" || ! sudo cp -a -- "$backup$path" "$path"; then
                    cf_warn "Automatic file rollback failed for $path; restore it from $backup$path manually."
                    rollback_failed=1
                fi
            else
                if ! sudo rm -f -- "$path"; then
                    cf_warn "Could not remove partially installed file: $path"
                    rollback_failed=1
                fi
            fi
        done
        if (( ! rollback_failed )); then
            if sudo test -f "$txn/OWNERSHIP_PRESENT"; then
                if ! sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "$ownership_backup" "$ownership_ledger"; then
                    cf_warn "Could not restore the previous ownership ledger: $ownership_ledger"
                    rollback_failed=1
                fi
            elif sudo test -f "$txn/OWNERSHIP_ABSENT"; then
                sudo rm -f -- "$ownership_ledger" || rollback_failed=1
            fi
        fi
        if (( rollback_failed )); then
            cf_warn "Rollback was incomplete; preserving the root-owned journal and backups at $txn. Run ./recover.sh --dry-run, then ./recover.sh."
        else
            sudo rm -rf -- "$txn" || cf_warn "Rollback completed, but transaction cleanup failed; inspect $txn."
        fi
        return 1
    fi

    sudo rm -rf -- "$txn" || cf_warn "Installed successfully; transaction is marked COMMITTED and can be safely cleaned later: $txn"
    return 0
}


# A rollback may replace only the alias that still points to Cutefish or the
# exact previous target recorded in the snapshot. This prevents a stale snapshot
# from silently replacing a display manager the user selected afterwards.
cf_validate_rollback_alias_state() {
    local alias_path="$1" previous_target="$2" current_target
    if [[ ! -e "$alias_path" && ! -L "$alias_path" ]]; then
        return 0
    fi
    [[ -L "$alias_path" ]] || {
        cf_error "Display-manager alias is now a regular file; refusing to replace it: $alias_path"
        return 1
    }
    current_target="$(readlink -m -- "$alias_path" 2>/dev/null)" || {
        cf_error "Cannot resolve the current display-manager alias: $alias_path"
        return 1
    }
    case "$current_target" in
        /usr/lib/systemd/system/cutefish-dm.service|/etc/systemd/system/cutefish-dm.service)
            return 0 ;;
    esac
    if [[ -n "$previous_target" && "$current_target" == "$previous_target" ]]; then
        return 0
    fi
    cf_error "Display-manager alias changed after the Cutefish snapshot (now $current_target; saved previous target ${previous_target:-<none>}); refusing to overwrite the user's selection."
    return 1
}

# The installer changes the default to graphical.target. A later, different
# target is a user decision and must not be overwritten by a stale snapshot.
cf_validate_rollback_default_target_state() {
    local previous_target="$1" current_target
    current_target="$(systemctl get-default 2>/dev/null)" || {
        cf_error 'Cannot read the current systemd default target; refusing to change it.'
        return 1
    }
    if [[ "$current_target" == graphical.target || "$current_target" == "$previous_target" ]]; then
        return 0
    fi
    cf_error "Systemd default target changed after the Cutefish snapshot (now $current_target; saved previous target $previous_target); refusing to overwrite the user's selection."
    return 1
}

# Test whether the saved previous display manager is already restored. This
# includes its enable/mask and active state; an alias/default target alone is
# not enough (configure may have disabled the DM just before failing).
cf_dm_unit_state_matches() {
    local unit="$1" expected_enabled="$2" expected_active="$3" skip_active="${4:-0}"
    local actual_enabled expected_norm actual_norm
    [[ -n "$unit" ]] || return 0
    actual_enabled="$(systemctl is-enabled "$unit" 2>/dev/null || true)"
    case "$expected_enabled" in yes|enabled|linked|alias) expected_norm='enabled' ;; enabled-runtime|linked-runtime) expected_norm='enabled-runtime' ;; no|disabled) expected_norm='disabled' ;; *) expected_norm="$expected_enabled" ;; esac
    case "$actual_enabled" in yes|enabled|linked|alias) actual_norm='enabled' ;; enabled-runtime|linked-runtime) actual_norm='enabled-runtime' ;; no|disabled) actual_norm='disabled' ;; *) actual_norm="$actual_enabled" ;; esac
    [[ "$actual_norm" == "$expected_norm" ]] || return 1
    if [[ "$skip_active" == 1 && "$expected_active" == yes ]]; then return 0; fi
    if [[ "$expected_active" == yes ]]; then
        systemctl is-active --quiet "$unit" 2>/dev/null
    else
        ! systemctl is-active --quiet "$unit" 2>/dev/null
    fi
}

# Return success only when Cutefish DM is demonstrably selected/active. This is
# used by the no-snapshot rollback path so a routine rollback call cannot
# change an unrelated desktop's default target.
cf_dm_alias_points_to_cutefish() {
    local alias_path="${1:-/etc/systemd/system/display-manager.service}" resolved
    [[ -L "$alias_path" ]] || return 1
    resolved="$(readlink -f -- "$alias_path" 2>/dev/null)" || return 1
    [[ "$resolved" == /usr/lib/systemd/system/cutefish-dm.service ||        "$resolved" == /etc/systemd/system/cutefish-dm.service ]]
}

cf_cutefish_dm_transition_present() {
    local alias_path="${1:-/etc/systemd/system/display-manager.service}" service="${2:-cutefish-dm.service}" enabled
    cf_dm_alias_points_to_cutefish "$alias_path" && return 0
    enabled="$(systemctl is-enabled "$service" 2>/dev/null || true)"
    case "$enabled" in
        enabled|enabled-runtime|linked|linked-runtime|alias) return 0 ;;
    esac
    systemctl is-active --quiet "$service" 2>/dev/null
}

# Missing rollback state is never guessed. Without an explicit emergency flag,
# an active Cutefish DM is left untouched so the user can inspect/recover it.
cf_rollback_without_snapshot() {
    local alias_path="${1:-/etc/systemd/system/display-manager.service}"
    local service="${2:-cutefish-dm.service}" emergency="${3:-0}"
    if ! cf_cutefish_dm_transition_present "$alias_path" "$service"; then
        cf_log 'No Cutefish DM transition detected; preserving current display-manager state and default target.'
        return 0
    fi
    if [[ "$emergency" != 1 ]]; then
        cf_error 'Cutefish DM is selected/active but no valid original snapshot exists. No systemd changes were made; use --emergency-multi-user only for an intentional TTY-only boot.'
        return 1
    fi
    cf_warn 'Explicit emergency TTY fallback requested: disabling Cutefish DM and selecting multi-user.target.'
    sudo systemctl disable --now "$service" || cf_warn "Could not fully stop/disable $service."
    if cf_dm_alias_points_to_cutefish "$alias_path"; then sudo rm -f -- "$alias_path"; fi
    sudo systemctl set-default multi-user.target
    sudo systemctl daemon-reload
    cf_warn 'Emergency TTY fallback complete. Identify and re-enable the previous display manager manually.'
}


cf_restore_ownership_ledger() {
    local txn="$1" ledger="$CUTEFISH_STATE_DIR/manifests/owned-files.tsv" present=0 absent=0
    if sudo test -e "$txn/OWNERSHIP_PRESENT" || sudo test -L "$txn/OWNERSHIP_PRESENT"; then
        sudo test -f "$txn/OWNERSHIP_PRESENT" && ! sudo test -L "$txn/OWNERSHIP_PRESENT" || {
            cf_error "Invalid OWNERSHIP_PRESENT marker in transaction: $txn"
            return 1
        }
        [[ "$(sudo stat -c '%u:%a' -- "$txn/OWNERSHIP_PRESENT")" == 0:600 ]] || {
            cf_error "Ownership-present marker permissions are invalid in transaction: $txn"
            return 1
        }
        present=1
    fi
    if sudo test -e "$txn/OWNERSHIP_ABSENT" || sudo test -L "$txn/OWNERSHIP_ABSENT"; then
        sudo test -f "$txn/OWNERSHIP_ABSENT" && ! sudo test -L "$txn/OWNERSHIP_ABSENT" || {
            cf_error "Invalid OWNERSHIP_ABSENT marker in transaction: $txn"
            return 1
        }
        [[ "$(sudo stat -c '%u:%a' -- "$txn/OWNERSHIP_ABSENT")" == 0:600 ]] || {
            cf_error "Ownership-absent marker permissions are invalid in transaction: $txn"
            return 1
        }
        absent=1
    fi
    (( present + absent == 1 )) || {
        cf_error "Transaction must contain exactly one ownership snapshot marker: $txn"
        return 1
    }
    [[ ! -L "$ledger" ]] || { cf_error "Refusing to restore ownership ledger through a symlink: $ledger"; return 1; }
    if [[ -e "$ledger" ]]; then
        [[ -f "$ledger" && "$(stat -c '%u:%a' -- "$ledger")" == "$(id -u):600" ]] || {
            cf_error "Existing ownership ledger is not a regular current-user-owned mode-0600 file: $ledger"
            return 1
        }
    fi
    if (( present )); then
        sudo test -f "$txn/ownership.before.tsv" && ! sudo test -L "$txn/ownership.before.tsv" || {
            cf_error "Ownership ledger backup is missing or invalid in transaction: $txn"
            return 1
        }
        [[ "$(sudo stat -c '%u:%a' -- "$txn/ownership.before.tsv")" == 0:600 ]] || {
            cf_error "Ownership ledger backup permissions are invalid in transaction: $txn"
            return 1
        }
        sudo install -o "$(id -u)" -g "$(id -g)" -m 0600 -- "$txn/ownership.before.tsv" "$ledger"
    else
        sudo rm -f -- "$ledger"
    fi
}

# Remove only a genuinely empty transaction directory. A non-empty directory
# without a valid journal may contain user data or partial recovery evidence.
cf_remove_empty_transaction_dir() {
    local txn="$1" first_entry
    sudo test -d "$txn" && ! sudo test -L "$txn" || return 1
    first_entry="$(sudo find "$txn" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" || return 1
    [[ -z "$first_entry" ]] || return 1
    sudo rmdir -- "$txn"
}

# Legacy 0.1.0/0.1.1 journals record only action + path. Without the staged
# fingerprint, a present destination is ambiguous: it may be a partial write
# or a user edit made after interruption. Preserve it and retain the journal.
cf_legacy_recovery_entry_is_ambiguous() {
    local action="$1" path="$2" backup="$3" current_fp backup_fp
    case "$action" in
        NEW)
            [[ -e "$path" || -L "$path" ]]
            return $? ;;
        OLD)
            if [[ ! -e "$path" && ! -L "$path" ]]; then return 1; fi
            current_fp="$(cf_path_fingerprint "$path" 1 2>/dev/null || true)"
            backup_fp="$(cf_path_fingerprint "$backup" 1 2>/dev/null || true)"
            [[ -n "$current_fp" && -n "$backup_fp" && "$current_fp" == "$backup_fp" ]] && return 1
            return 0 ;;
        *) return 0 ;;
    esac
}

# Keep a cumulative ownership manifest for uninstall, and a separate exact
# manifest for deciding whether the current source build can be skipped.
cf_merge_owned_manifest() {
    local previous="$1" current="$2" destination="$3" tmp input path
    local -A seen=()
    tmp="$(mktemp "$(dirname -- "$destination")/.manifest.XXXXXX")" || return 1
    for input in "$previous" "$current"; do
        [[ -f "$input" && ! -L "$input" ]] || continue
        while IFS= read -r path || [[ -n "$path" ]]; do
            [[ -n "$path" ]] || continue
            if ! cf_validate_system_path "$path" 1; then
                if [[ "$input" == "$current" ]]; then
                    rm -f -- "$tmp"
                    cf_error "Unsafe path in newly generated install manifest: $path"
                    return 1
                fi
                cf_warn "Ignoring unsafe legacy manifest entry while migrating ownership tracking: $path"
                continue
            fi
            if [[ -z "${seen[$path]+x}" ]]; then
                seen["$path"]=1
                printf '%s\n' "$path" >> "$tmp"
            fi
        done < "$input"
    done
    if ! sort -u -o "$tmp" -- "$tmp"; then rm -f -- "$tmp"; return 1; fi
    chmod 0600 -- "$tmp"
    mv -fT -- "$tmp" "$destination"
}

cf_write_dm_snapshot() {
    local dest="$1" previous_unit="$2" previous_enabled="$3" previous_active="$4" previous_target="$5" alias_target="$6" tmp
    tmp="$(mktemp)"
    {
        printf 'PREVIOUS_UNIT=%s\n' "$previous_unit"
        printf 'PREVIOUS_ENABLED=%s\n' "$previous_enabled"
        printf 'PREVIOUS_ACTIVE=%s\n' "$previous_active"
        printf 'PREVIOUS_TARGET=%s\n' "$previous_target"
        printf 'PREVIOUS_ALIAS_TARGET=%s\n' "$alias_target"
    } > "$tmp"
    sudo install -o root -g root -m 0600 -- "$tmp" "$dest"
    rm -f -- "$tmp"
}

cf_read_dm_snapshot() {
    local file="$1" key value tmp
    local -A seen=()
    PREVIOUS_UNIT=''
    PREVIOUS_ENABLED='no'
    PREVIOUS_ACTIVE='no'
    PREVIOUS_TARGET='multi-user.target'
    PREVIOUS_ALIAS_TARGET=''
    [[ -f "$file" && ! -L "$file" ]] || return 1
    local dir_meta file_meta
    dir_meta="$(sudo stat -c '%u:%a' -- "$(dirname -- "$file")" 2>/dev/null)" || return 1
    file_meta="$(sudo stat -c '%u:%a' -- "$file" 2>/dev/null)" || return 1
    [[ "$dir_meta" == 0:700 && "$file_meta" == 0:600 ]] || return 1
    tmp="$(mktemp)"
    if ! sudo cat -- "$file" | tee "$tmp" >/dev/null; then rm -f "$tmp"; return 1; fi
    while IFS='=' read -r key value || [[ -n "${key:-}" ]]; do
        [[ -n "$key" && -z "${seen[$key]+x}" ]] || { rm -f "$tmp"; return 1; }
        seen[$key]=1
        case "$key" in
            PREVIOUS_UNIT) PREVIOUS_UNIT="$value" ;;
            PREVIOUS_ENABLED) PREVIOUS_ENABLED="$value" ;;
            PREVIOUS_ACTIVE) PREVIOUS_ACTIVE="$value" ;;
            PREVIOUS_TARGET) PREVIOUS_TARGET="$value" ;;
            PREVIOUS_ALIAS_TARGET) PREVIOUS_ALIAS_TARGET="$value" ;;
            *) rm -f "$tmp"; return 1 ;;
        esac
    done < "$tmp"
    rm -f -- "$tmp"
    for key in PREVIOUS_UNIT PREVIOUS_ENABLED PREVIOUS_ACTIVE PREVIOUS_TARGET PREVIOUS_ALIAS_TARGET; do
        [[ -n "${seen[$key]+x}" ]] || return 1
    done
    [[ -z "$PREVIOUS_UNIT" || "$PREVIOUS_UNIT" =~ ^[A-Za-z0-9_.@:-]+\.service$ ]] || return 1
    [[ "$PREVIOUS_ENABLED" =~ ^(yes|no|enabled|enabled-runtime|linked|linked-runtime|alias|disabled|masked|masked-runtime|static|indirect|generated|transient|not-found|unknown)$ ]] || return 1
    [[ "$PREVIOUS_ACTIVE" == yes || "$PREVIOUS_ACTIVE" == no ]] || return 1
    [[ "$PREVIOUS_TARGET" =~ ^[A-Za-z0-9_.@:-]+\.target$ ]] || return 1
    if [[ -n "$PREVIOUS_ALIAS_TARGET" ]]; then
        [[ "$PREVIOUS_ALIAS_TARGET" == /usr/lib/systemd/system/*.service || "$PREVIOUS_ALIAS_TARGET" == /etc/systemd/system/*.service ]] || return 1
        local canonical_alias
        canonical_alias="$(realpath -m -- "$PREVIOUS_ALIAS_TARGET" 2>/dev/null)" || return 1
        [[ "$canonical_alias" == "$PREVIOUS_ALIAS_TARGET" ]] || return 1
    fi
    return 0
}
