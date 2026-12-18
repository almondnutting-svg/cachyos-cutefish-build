#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/safety.sh"

NO_START=0
EMERGENCY_MULTI_USER=0
while (($#)); do
    case "$1" in
        --no-start) NO_START=1; shift ;;
        --emergency-multi-user) EMERGENCY_MULTI_USER=1; shift ;;
        --help|-h) printf 'Usage: ./rollback.sh [--no-start] [--emergency-multi-user]\n'; exit 0 ;;
        *) cf_die "Unknown rollback option: $1" ;;
    esac
done
cf_require_nonroot
cf_prepare_workspace
cf_acquire_lock
cf_init_log rollback
cf_check_arch_linux
cf_require_sudo

BACKUP=/var/lib/cutefish-cachyos-installer/display-manager.before-cutefish
ALIAS=/etc/systemd/system/display-manager.service

if ! sudo test -f "$BACKUP" || sudo test -L "$BACKUP"; then
    cf_warn 'No valid pre-Cutefish display-manager snapshot exists.'
    cf_rollback_without_snapshot "$ALIAS" cutefish-dm.service "$EMERGENCY_MULTI_USER" ||
        cf_die 'Rollback stopped without changing the system. Inspect the display-manager state and snapshot before retrying.'
    exit 0
fi
cf_read_dm_snapshot "$BACKUP" || cf_die "The saved display-manager snapshot is invalid: $BACKUP"
cf_validate_rollback_alias_state "$ALIAS" "$PREVIOUS_ALIAS_TARGET" || cf_die 'The display-manager alias no longer matches the saved Cutefish transition. No changes were made.'
cf_validate_rollback_default_target_state "$PREVIOUS_TARGET" || cf_die 'The systemd default target changed after the snapshot. No changes were made.'
if [[ -n "$PREVIOUS_ALIAS_TARGET" && ! -f "$PREVIOUS_ALIAS_TARGET" ]]; then
    cf_die "The previous display-manager unit file is no longer present: $PREVIOUS_ALIAS_TARGET. No changes were made."
fi

# If the previous state is already restored, consume the stale snapshot without
# re-enabling an older DM over a selection the user may have made later.
current_alias_target=''
if [[ -L "$ALIAS" ]]; then current_alias_target="$(readlink -f -- "$ALIAS" 2>/dev/null || true)"; fi
cutefish_enabled_state="$(systemctl is-enabled cutefish-dm.service 2>/dev/null || true)"
cutefish_active_state=0
systemctl is-active --quiet cutefish-dm.service 2>/dev/null && cutefish_active_state=1 || true
case "$cutefish_enabled_state" in enabled|enabled-runtime|linked|linked-runtime|alias) cutefish_enabled_state=1 ;; *) cutefish_enabled_state=0 ;; esac
if [[ "$current_alias_target" == "$PREVIOUS_ALIAS_TARGET" ]] && \
   [[ "$PREVIOUS_TARGET" == "$(systemctl get-default 2>/dev/null || true)" ]] && \
   (( cutefish_enabled_state == 0 && cutefish_active_state == 0 )) && \
   cf_dm_unit_state_matches "$PREVIOUS_UNIT" "$PREVIOUS_ENABLED" "$PREVIOUS_ACTIVE"; then
    sudo rm -f -- "$BACKUP" || cf_die "Previous display-manager state is restored, but the stale snapshot could not be removed: $BACKUP"
    cf_log 'Previous display-manager alias, enable state, active state and default target were already restored; consumed the stale snapshot without changing the current selection.'
    exit 0
fi

cf_log 'Disabling Cutefish DM and restoring the saved display-manager state.'
if systemctl cat cutefish-dm.service >/dev/null 2>&1; then
    if (( NO_START )); then
        sudo systemctl disable cutefish-dm.service || cf_die 'Could not disable Cutefish DM; preserving the snapshot and current alias for manual recovery.'
    else
        sudo systemctl disable --now cutefish-dm.service || cf_die 'Could not disable Cutefish DM; preserving the snapshot and current alias for manual recovery.'
    fi
else
    cf_warn 'Cutefish DM unit is no longer installed; restoring the previous alias/default target without attempting to stop a missing unit.'
fi

if [[ -n "$PREVIOUS_UNIT" ]]; then
    case "$PREVIOUS_ENABLED" in
        yes|enabled|linked|alias)
            sudo systemctl unmask "$PREVIOUS_UNIT" >/dev/null 2>&1 || cf_die "Could not unmask the previous display manager: $PREVIOUS_UNIT"
            sudo systemctl enable "$PREVIOUS_UNIT" || cf_die "Could not enable the previous display manager: $PREVIOUS_UNIT" ;;
        enabled-runtime|linked-runtime)
            sudo systemctl unmask --runtime "$PREVIOUS_UNIT" >/dev/null 2>&1 || cf_die "Could not runtime-unmask the previous display manager: $PREVIOUS_UNIT"
            sudo systemctl enable --runtime "$PREVIOUS_UNIT" || cf_die "Could not runtime-enable the previous display manager: $PREVIOUS_UNIT" ;;
        no|disabled)
            sudo systemctl unmask "$PREVIOUS_UNIT" >/dev/null 2>&1 || cf_die "Could not unmask the previous display manager: $PREVIOUS_UNIT"
            sudo systemctl disable "$PREVIOUS_UNIT" >/dev/null 2>&1 || cf_die "Could not restore disabled state for $PREVIOUS_UNIT" ;;
        masked)
            sudo systemctl mask "$PREVIOUS_UNIT" || cf_die "Could not restore masked state: $PREVIOUS_UNIT" ;;
        masked-runtime)
            sudo systemctl mask --runtime "$PREVIOUS_UNIT" || cf_die "Could not restore runtime-masked state: $PREVIOUS_UNIT" ;;
        *)
            # Static/indirect/generated/transient units cannot or should not be
            # enabled directly. Their original display-manager alias is restored below.
            ;;
    esac
    sudo rm -f -- "$ALIAS"
    if [[ -n "$PREVIOUS_ALIAS_TARGET" ]]; then
        # Recreate the exact former alias only when its unit file still exists.
        if [[ -f "$PREVIOUS_ALIAS_TARGET" ]]; then
            sudo install -d -m 0755 /etc/systemd/system
            sudo ln -sfn -- "$PREVIOUS_ALIAS_TARGET" "$ALIAS"
        else
            cf_warn "Previous display-manager unit file no longer exists: $PREVIOUS_ALIAS_TARGET"
        fi
    fi
    if [[ "$PREVIOUS_ACTIVE" == yes && "$NO_START" == 0 ]]; then
        sudo systemctl start "$PREVIOUS_UNIT" || cf_die "Could not start previous display manager $PREVIOUS_UNIT; the snapshot is retained for recovery."
    elif [[ "$PREVIOUS_ACTIVE" == no ]] && systemctl is-active --quiet "$PREVIOUS_UNIT" 2>/dev/null; then
        sudo systemctl stop "$PREVIOUS_UNIT" || cf_die "Could not restore the previously inactive state of $PREVIOUS_UNIT; the snapshot is retained."
    fi
    if ! cf_dm_unit_state_matches "$PREVIOUS_UNIT" "$PREVIOUS_ENABLED" "$PREVIOUS_ACTIVE" "$NO_START"; then
        cf_die "The previous display-manager state did not verify after rollback; the snapshot is retained at $BACKUP."
    fi
else
    # The system had no display-manager alias before Cutefish was configured.
    sudo rm -f -- "$ALIAS"
fi

sudo systemctl set-default "$PREVIOUS_TARGET"
sudo systemctl daemon-reload
sudo rm -f -- "$BACKUP" || cf_die "Display-manager state was restored, but the snapshot could not be consumed: $BACKUP"
cf_log "Rollback completed. Restored default target: $PREVIOUS_TARGET. The one-time snapshot was consumed."
if (( NO_START )); then cf_log 'Previous display manager was not started (--no-start).'; fi
