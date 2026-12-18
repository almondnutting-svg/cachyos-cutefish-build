#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/safety.sh"

cf_require_nonroot
cf_validate_config
cf_prepare_workspace
cf_acquire_lock
cf_init_log configure
cf_check_arch_linux
cf_require_sudo

STATE_ROOT=/var/lib/cutefish-cachyos-installer
BACKUP="$STATE_ROOT/display-manager.before-cutefish"
DM_SERVICE=cutefish-dm.service
ALIAS=/etc/systemd/system/display-manager.service
GREETER_HOME=/var/lib/cutefish-greeter

cf_log 'Running strict readiness checks before touching the current display manager.'
"$SCRIPT_DIR/../doctor.sh" --dm-ready

if [[ -e "$ALIAS" && ! -L "$ALIAS" ]]; then
    cf_die "$ALIAS exists but is not a symlink; refusing to overwrite a non-standard display-manager file."
fi

if getent passwd cutefish-greeter >/dev/null; then
    cf_log 'cutefish-greeter already exists; preserving the existing account.'
else
    cf_log 'Creating the upstream-required unprivileged Cutefish greeter account.'
    sudo useradd --system --user-group --home-dir "$GREETER_HOME" --create-home cutefish-greeter
fi
entry="$(getent passwd cutefish-greeter)"
IFS=: read -r _ _ greeter_uid _ _ greeter_home _ <<< "$entry"
[[ "$greeter_uid" =~ ^[1-9][0-9]*$ && "$greeter_uid" != "$(id -u)" ]] || cf_die "cutefish-greeter must be a non-root, unprivileged account with its own UID (found UID '$greeter_uid'); refusing to enable the greeter."
[[ "$greeter_home" == "$GREETER_HOME" ]] || cf_die "Existing cutefish-greeter account has unexpected home '$greeter_home'; expected '$GREETER_HOME'. No ownership changes were made."
if [[ -L "$GREETER_HOME" || ( -e "$GREETER_HOME" && ! -d "$GREETER_HOME" ) ]]; then
    cf_die "Greeter home is not a real directory: $GREETER_HOME"
fi
if [[ -d "$GREETER_HOME" ]]; then
    current_owner="$(stat -c '%u' -- "$GREETER_HOME")"
    [[ "$current_owner" == "$greeter_uid" ]] || cf_die "Greeter home is owned by UID $current_owner, not $greeter_uid; refusing to take it over."
else
    sudo install -d -o cutefish-greeter -g cutefish-greeter -m 0750 "$GREETER_HOME"
fi

if sudo test -L "$STATE_ROOT" || { sudo test -e "$STATE_ROOT" && ! sudo test -d "$STATE_ROOT"; }; then
    cf_die "Display-manager state path is not a real directory: $STATE_ROOT"
fi
if sudo test -d "$STATE_ROOT"; then
    state_root_meta="$(sudo stat -c '%u:%a' -- "$STATE_ROOT")"
    [[ "$state_root_meta" == 0:700 ]] || cf_die "Existing display-manager state directory must already be root-owned mode 0700; got $state_root_meta. Refusing to change permissions on an existing path."
else
    sudo install -d -o root -g root -m 0700 "$STATE_ROOT"
    state_root_meta="$(sudo stat -c '%u:%a' -- "$STATE_ROOT")"
    [[ "$state_root_meta" == 0:700 ]] || cf_die "Could not create a root-owned mode-0700 display-manager state directory; got $state_root_meta."
fi
if sudo test -e "$BACKUP"; then
    sudo test -f "$BACKUP" && ! sudo test -L "$BACKUP" || cf_die "Display-manager snapshot path is not a regular file: $BACKUP"
    cf_read_dm_snapshot "$BACKUP" || cf_die "Existing display-manager snapshot is invalid; refusing to change systemd state: $BACKUP"
    cf_validate_rollback_alias_state "$ALIAS" "$PREVIOUS_ALIAS_TARGET" || cf_die "Display-manager alias changed since the original snapshot. Refusing to replace the user's current selection."
    cf_validate_rollback_default_target_state "$PREVIOUS_TARGET" || cf_die "Systemd default target changed since the original snapshot. Refusing to replace the user's current selection."
    cf_log "Keeping the original pre-Cutefish snapshot: $BACKUP"
else
    previous_unit=''
    previous_enabled='not-found'
    previous_active='no'
    previous_target="$(systemctl get-default)"
    alias_target=''
    if [[ -L "$ALIAS" ]]; then
        alias_target="$(readlink -f -- "$ALIAS" 2>/dev/null || true)"
        [[ "$alias_target" == /usr/lib/systemd/system/*.service || "$alias_target" == /etc/systemd/system/*.service ]] || cf_die "Cannot safely identify the current display-manager target: $alias_target"
        previous_unit="$(basename -- "$alias_target")"
        [[ "$previous_unit" == "$DM_SERVICE" ]] && cf_die 'Cutefish DM is already the active target, but no rollback snapshot exists. Refusing to overwrite recovery state.'
        if [[ -n "$previous_unit" ]]; then
            previous_enabled="$(systemctl is-enabled "$previous_unit" 2>/dev/null || true)"
            case "$previous_enabled" in
                enabled|enabled-runtime|linked|linked-runtime|alias|disabled|masked|masked-runtime|static|indirect|generated|transient) ;;
                *) cf_die "Could not reliably snapshot the previous display-manager enable state ('$previous_enabled' for $previous_unit). No display-manager changes have been made." ;;
            esac
            systemctl is-active "$previous_unit" >/dev/null 2>&1 && previous_active='yes' || previous_active='no'
        fi
    fi
    [[ "$previous_target" =~ ^[A-Za-z0-9_.@:-]+\.target$ ]] || cf_die "Unexpected systemd default target: $previous_target"
    cf_write_dm_snapshot "$BACKUP" "$previous_unit" "$previous_enabled" "$previous_active" "$previous_target" "$alias_target"
    cf_log "Saved rollback snapshot at $BACKUP"
fi

CHANGES_STARTED=0
cf_auto_rollback() {
    local status=$?
    if (( status != 0 && CHANGES_STARTED )); then
        trap - EXIT ERR INT TERM
        cf_warn 'Display-manager transition failed. Attempting automatic restoration of the saved previous state.'
        "$SCRIPT_DIR/rollback.sh" || cf_warn 'Automatic rollback reported an error; run ./rollback.sh manually from the TTY.'
    fi
    exit "$status"
}
trap cf_auto_rollback EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sudo systemctl daemon-reload
if [[ -L "$ALIAS" ]]; then
    current_target="$(basename -- "$(readlink -f -- "$ALIAS" 2>/dev/null || true)")"
    if [[ -n "$current_target" && "$current_target" != "$DM_SERVICE" ]]; then
        cf_log "Disabling the previous display manager for next boot (keeping active session running): $current_target"
        CHANGES_STARTED=1
        sudo systemctl disable "$current_target"
    fi
    # The original alias is already protected by the root-only snapshot. Remove
    # any residual alias now so systemctl can create Cutefish's service alias.
    CHANGES_STARTED=1
    sudo rm -f -- "$ALIAS"
fi

cf_log 'Setting graphical.target as the default target.'
CHANGES_STARTED=1
sudo systemctl set-default graphical.target
cf_log "Enabling $DM_SERVICE for the next boot (it will not be started in this TTY)."
sudo systemctl enable "$DM_SERVICE"
sudo systemctl daemon-reload
systemctl is-enabled "$DM_SERVICE" >/dev/null 2>&1 || cf_die "$DM_SERVICE did not become enabled."

if [[ -L "$ALIAS" ]]; then
    alias_now="$(basename -- "$(readlink -f -- "$ALIAS" 2>/dev/null || true)")"
    [[ "$alias_now" == "$DM_SERVICE" ]] || cf_die "display-manager.service does not point to $DM_SERVICE after enable."
else
    cf_die 'systemctl did not create display-manager.service; refusing to claim Cutefish DM is configured.'
fi

trap - EXIT INT TERM
cf_log 'Cutefish DM is enabled and verified for the next graphical boot.'
cf_log 'No display manager was started in the current TTY. Reboot only after reviewing this result.'
