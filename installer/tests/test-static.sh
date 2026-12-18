#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
pass() { printf '[ OK ] %s\n' "$*"; }

mapfile -t scripts < <(find "$ROOT" -type f -name '*.sh' -print | sort)
for script in "${scripts[@]}"; do bash -n "$script" || fail "Bash syntax: $script"; done
bash -n "$ROOT/config/components.conf"
pass "Bash syntax checked for ${#scripts[@]} scripts"

for required in install.sh doctor.sh rollback.sh uninstall.sh recover.sh scripts/install.sh scripts/build.sh scripts/configure.sh scripts/rollback.sh scripts/doctor.sh scripts/uninstall.sh scripts/update.sh scripts/status.sh scripts/fetch-ghostty-vt.sh; do
    [[ -x "$ROOT/$required" ]] || fail "Missing/non-executable: $required"
done
for list in config/packages-build.txt config/packages-runtime.txt config/components.conf; do
    [[ -s "$ROOT/$list" ]] || fail "Missing/empty config: $list"
done

ROOT="$ROOT" bash -c '
    source "$ROOT/config/components.conf"
    expected=(cutefish-toolkit cutefish-framework qt-plugins icons cutefish-core cutefish-dm filemanager terminal xdg-desktop-portal-cutefish settings system-monitor text-editor video-player calendar calculator clock disk-utility preview cutefish-compositor wallpapers)
    [[ "${CUTEFISH_BUILD_ORDER[*]}" == "${expected[*]}" ]] || { echo "Build order differs from upstream order" >&2; exit 1; }
    declare -A seen=()
    for repo in "${CUTEFISH_BUILD_ORDER[@]}"; do
        [[ -z "${seen[$repo]+x}" ]] || { echo "Duplicate build-order entry: $repo" >&2; exit 1; }
        seen[$repo]=1
    done
    for repo in "${CUTEFISH_REQUIRED_REPOS[@]}" "${CUTEFISH_RECOMMENDED_REPOS[@]}" "${CUTEFISH_OPTIONAL_REPOS[@]}" "$CUTEFISH_DM_REPO"; do
        [[ -n "${seen[$repo]+x}" ]] || { echo "Selected component missing from build order: $repo" >&2; exit 1; }
    done
    [[ " ${CUTEFISH_REQUIRED_REPOS[*]} " == *" filemanager "* ]]
    [[ " ${CUTEFISH_REQUIRED_REPOS[*]} " == *" icons "* ]]
    [[ " ${CUTEFISH_REQUIRED_REPOS[*]} " == *" wallpapers "* ]]
    [[ " ${CUTEFISH_OPTIONAL_REPOS[*]} " == *" qt-plugins "* ]]
'
pass 'Component sets and exact upstream build order validated'

grep -Fxq seatd "$ROOT/config/packages-build.txt" || fail 'Arch package seatd (libseat provider) is missing'
grep -Fxq pcre2 "$ROOT/config/packages-build.txt" || fail 'Arch package pcre2 is missing'
if grep -Fxq libpcre2 "$ROOT/config/packages-build.txt"; then fail 'Invalid Arch package name libpcre2; use pcre2'; fi
grep -Eq '[[:space:]]xcursor([[:space:]\\]|$)' "$ROOT/scripts/lib/packages.sh" || fail 'pkg-config module xcursor is missing'
if grep -Eq '(^|[[:space:]])libxcursor([[:space:]]|$)' "$ROOT/scripts/lib/packages.sh"; then fail 'Invalid pkg-config module libxcursor; use xcursor'; fi
if grep -Fxq libseat "$ROOT/config/packages-build.txt"; then fail 'Invalid Arch package libseat; use seatd'; fi
grep -Fxq wpa_supplicant "$ROOT/config/packages-runtime.txt" || fail 'Wi-Fi supplicant package is missing'
grep -Fxq qt6-xcb-private-headers "$ROOT/config/packages-full.txt" || fail 'Qt private XCB headers package missing for full profile'
if grep -RInE 'pacman[[:space:]]+-[A-Za-z]*[yY].*[[:space:]]--(ignore|overwrite)' "$ROOT/scripts"; then fail 'Unsafe pacman override detected'; fi
if grep -RInE 'sudo[[:space:]]+cmake[[:space:]]+--install' "$ROOT" --include='*.sh'; then fail 'Upstream CMake install must never execute as root'; fi
pass 'Package manifests and privileged-command safety checks passed'
if grep -Fq 'rm -rf -- "$ZIG_CACHE"' "$ROOT/scripts/fetch-ghostty-vt.sh"; then fail 'Zig global cache must never be recursively deleted as an assumed installer directory'; fi
grep -Fq 'zig-global-cache-cutefish-0.1.4' "$ROOT/scripts/fetch-ghostty-vt.sh" || fail 'Marked Zig global cache path missing'
grep -Fq '.ghostty-stage.' "$ROOT/scripts/fetch-ghostty-vt.sh" || fail 'Unique terminal staging directory missing'

TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT
mkdir -p "$TEST_ROOT/home" "$TEST_ROOT/fakebin" "$TEST_ROOT/seed"
git -C "$TEST_ROOT/seed" init -q
git -C "$TEST_ROOT/seed" config user.email installer-test@example.invalid
git -C "$TEST_ROOT/seed" config user.name installer-test
printf 'cmake_minimum_required(VERSION 3.22)\n' > "$TEST_ROOT/seed/CMakeLists.txt"
git -C "$TEST_ROOT/seed" add CMakeLists.txt
git -C "$TEST_ROOT/seed" commit -qm initial
REAL_GIT="$(command -v git)"
cat > "$TEST_ROOT/fakebin/git" <<'GIT_WRAPPER'
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ "${1:-}" == clone ]]; then
    url="${@: -2:1}"
    destination="${@: -1}"
    "$CF_REAL_GIT" clone --depth 1 "file://$CF_TEST_SEED" "$destination" >/dev/null 2>&1
    "$CF_REAL_GIT" -C "$destination" remote set-url origin "$url"
else
    exec "$CF_REAL_GIT" "$@"
fi
GIT_WRAPPER
chmod +x "$TEST_ROOT/fakebin/git"

ROOT="$ROOT" TEST_ROOT="$TEST_ROOT" HOME="$TEST_ROOT/home" CUTEFISH_WORKDIR="$TEST_ROOT/work" CF_REAL_GIT="$REAL_GIT" CF_TEST_SEED="$TEST_ROOT/seed" PATH="$TEST_ROOT/fakebin:$PATH" bash <<'TESTS'
set -Eeuo pipefail
source "$ROOT/scripts/lib/common.sh"
source "$ROOT/scripts/lib/safety.sh"
source "$ROOT/scripts/lib/sources.sh"
source "$ROOT/scripts/lib/archive.sh"
cf_prepare_workspace

# Workspace preparation must not chmod or absorb arbitrary pre-existing directories.
mkdir -m 0755 "$TEST_ROOT/unsafe-workspace"
! (
    CUTEFISH_WORKDIR="$TEST_ROOT/unsafe-workspace"
    CUTEFISH_SOURCE_DIR="$CUTEFISH_WORKDIR/upstream"
    CUTEFISH_BUILD_DIR="$CUTEFISH_WORKDIR/build"
    CUTEFISH_STATE_DIR="$CUTEFISH_WORKDIR/state"
    CUTEFISH_LOG_DIR="$CUTEFISH_WORKDIR/logs"
    cf_prepare_workspace
) >/dev/null 2>&1
[[ "$(stat -c '%a' "$TEST_ROOT/unsafe-workspace")" == 755 ]]
mkdir -m 0700 "$TEST_ROOT/safe-workspace"
mkdir -m 0700 "$TEST_ROOT/safe-workspace/upstream" "$TEST_ROOT/safe-workspace/build" "$TEST_ROOT/safe-workspace/state" "$TEST_ROOT/safe-workspace/logs"
printf 'keep me\n' > "$TEST_ROOT/safe-workspace/important-user-file"
! (
    CUTEFISH_WORKDIR="$TEST_ROOT/safe-workspace"
    CUTEFISH_SOURCE_DIR="$CUTEFISH_WORKDIR/upstream"
    CUTEFISH_BUILD_DIR="$CUTEFISH_WORKDIR/build"
    CUTEFISH_STATE_DIR="$CUTEFISH_WORKDIR/state"
    CUTEFISH_LOG_DIR="$CUTEFISH_WORKDIR/logs"
    cf_prepare_workspace
) >/dev/null 2>&1
[[ -f "$TEST_ROOT/safe-workspace/important-user-file" ]]

# Approved destinations and path-traversal rejection.
cf_validate_system_path /usr/bin/cutefish-session 0
! cf_validate_system_path /usr/../../etc/shadow 0
! cf_validate_system_path /usr/local/../etc/sudoers 0
! cf_validate_system_path /opt/cutefish/bin/app 0
! cf_validate_system_path /etc/pam.d/cutefish 0
cf_validate_system_path /etc/pam.d/cutefish 1

# Public directories created under umask 077 must still be 0755; existing
# directories keep their original modes and symlinks cannot escape the root.
sudo() { command "$@"; }
public_root="$TEST_ROOT/public-root"
mkdir -m 0755 "$public_root"
mkdir -m 0711 "$public_root/existing"
cf_sudo_ensure_dir_tree "$public_root/existing/new/child" "$public_root"
[[ "$(stat -c '%a' "$public_root/existing")" == 711 ]]
[[ "$(stat -c '%a' "$public_root/existing/new")" == 755 ]]
[[ "$(stat -c '%a' "$public_root/existing/new/child")" == 755 ]]
mkdir -m 0755 "$TEST_ROOT/outside"
ln -s "$TEST_ROOT/outside" "$public_root/escape"
! cf_sudo_ensure_dir_tree "$public_root/escape/new" "$public_root" >/dev/null 2>&1

# Root-owned transaction storage is created outside the user workspace and
# existing unsafe permissions/symlinks are refused rather than repaired.
CF_TRANSACTION_STATE_ROOT="$TEST_ROOT/privileged-state"
CF_TRANSACTION_ROOT="$CF_TRANSACTION_STATE_ROOT/transactions"
cf_ensure_transaction_root
[[ "$(stat -c '%u:%a' "$CF_TRANSACTION_STATE_ROOT")" == "0:700" ]]
[[ "$(stat -c '%u:%a' "$CF_TRANSACTION_ROOT")" == "0:700" ]]
chmod 0755 "$CF_TRANSACTION_STATE_ROOT"
! cf_ensure_transaction_root >/dev/null 2>&1
chmod 0700 "$CF_TRANSACTION_STATE_ROOT"
rm -rf "$CF_TRANSACTION_ROOT"
mkdir -m 0700 "$TEST_ROOT/transaction-outside"
ln -s "$TEST_ROOT/transaction-outside" "$CF_TRANSACTION_ROOT"
! cf_ensure_transaction_root >/dev/null 2>&1
rm "$CF_TRANSACTION_ROOT"
cf_ensure_transaction_root

# A good in-tree symlink is accepted; absolute/out-of-tree links and special
# files are rejected before any privileged operation is attempted.
stage="$TEST_ROOT/stage"
mkdir -p "$stage/usr/bin" "$stage/usr/lib"
printf 'test-binary\n' > "$stage/usr/bin/test-app"
ln -s ../bin/test-app "$stage/usr/lib/test-app"
cf_validate_stage "$stage"
rm "$stage/usr/lib/test-app"
ln -s /etc/passwd "$stage/usr/lib/escape"
! cf_validate_stage "$stage" >/dev/null 2>&1
rm "$stage/usr/lib/escape"
mkfifo "$stage/usr/lib/fifo"
! cf_validate_stage "$stage" >/dev/null 2>&1
rm "$stage/usr/lib/fifo"

# Existing unowned files must never be overwritten or later removed on uninstall.
mkdir -p "$CUTEFISH_STATE_DIR/manifests"
printf 'outside data\n' > "$TEST_ROOT/unowned-existing-file"
pacman() { return 1; }
! cf_validate_existing_destination "$TEST_ROOT/unowned-existing-file" >/dev/null 2>&1
printf '%s\n' "$TEST_ROOT/unowned-existing-file" > "$CUTEFISH_STATE_DIR/manifests/test.install_manifest.txt"
CF_TRUST_LEGACY_MANIFESTS=1 cf_validate_existing_destination "$TEST_ROOT/unowned-existing-file"
rm -f "$CUTEFISH_STATE_DIR/manifests/test.install_manifest.txt"
# A live CMake manifest from the current build must never become historical
# ownership evidence, even when the legacy migration opt-in is enabled.
mkdir -p "$CUTEFISH_BUILD_DIR/test-component/cmake"
printf '%s\n' "$TEST_ROOT/unowned-existing-file" > "$CUTEFISH_BUILD_DIR/test-component/cmake/install_manifest.txt"
! CF_TRUST_LEGACY_MANIFESTS=1 cf_validate_existing_destination "$TEST_ROOT/unowned-existing-file" >/dev/null 2>&1
rm -rf "$CUTEFISH_BUILD_DIR/test-component"
# A migration ledger may already exist while other old component paths have
# not yet received fingerprints; only the explicit legacy opt-in permits them.
printf 'legacy component bytes\n' > "$TEST_ROOT/legacy-component-file"
printf '%s\n' "$TEST_ROOT/legacy-component-file" > "$CUTEFISH_STATE_DIR/manifests/legacy.install_manifest.txt"
printf '%s\t%s\n' "$TEST_ROOT/already-ledgered-file" 'F:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' > "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
CF_TRUST_LEGACY_MANIFESTS=1 cf_installer_owns_path "$TEST_ROOT/legacy-component-file"
printf 'tracked bytes\n' > "$TEST_ROOT/tracked-modified-file"
printf '%s\n' "$TEST_ROOT/tracked-modified-file" > "$CUTEFISH_STATE_DIR/manifests/tracked.install_manifest.txt"
tracked_fp="$(cf_path_fingerprint "$TEST_ROOT/tracked-modified-file")"
printf '%s\t%s\n' "$TEST_ROOT/tracked-modified-file" "$tracked_fp" > "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
printf 'changed bytes\n' > "$TEST_ROOT/tracked-modified-file"
! CF_TRUST_LEGACY_MANIFESTS=1 cf_installer_owns_path "$TEST_ROOT/tracked-modified-file"
rm -f "$CUTEFISH_STATE_DIR/manifests/legacy.install_manifest.txt" "$CUTEFISH_STATE_DIR/manifests/tracked.install_manifest.txt" "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
unset -f pacman

# Unsafe CMake manifests are rejected before sudo/pacman ownership queries.
printf '%s\n' /usr/../../etc/shadow > "$TEST_ROOT/bad-manifest"
! cf_install_staged_manifest "$stage" "$TEST_ROOT/bad-manifest" >/dev/null 2>&1
printf '%s\n' /opt/outside > "$TEST_ROOT/bad-manifest"
! cf_install_staged_manifest "$stage" "$TEST_ROOT/bad-manifest" >/dev/null 2>&1

# Archive extraction checks reject symlink escapes before tar is allowed to extract.
mkdir -p "$TEST_ROOT/safe-archive/root/bin" "$TEST_ROOT/safe-archive/root/lib"
printf 'safe\n' > "$TEST_ROOT/safe-archive/root/bin/app"
ln -s ../bin/app "$TEST_ROOT/safe-archive/root/lib/app"
tar -czf "$TEST_ROOT/safe.tar.gz" -C "$TEST_ROOT/safe-archive" root
cf_check_tar_paths "$TEST_ROOT/safe.tar.gz"
mkdir -p "$TEST_ROOT/unsafe-archive/root/lib"
ln -s ../../../../etc/passwd "$TEST_ROOT/unsafe-archive/root/lib/escape"
tar -czf "$TEST_ROOT/unsafe.tar.gz" -C "$TEST_ROOT/unsafe-archive" root
! (cf_check_tar_paths "$TEST_ROOT/unsafe.tar.gz") >/dev/null 2>&1

# Exact official origin verification and atomic clone into a clean target.
cf_clone_repo testrepo https://github.com/cutefishos/testrepo.git "$CUTEFISH_SOURCE_DIR/testrepo"
[[ -f "$CUTEFISH_SOURCE_DIR/testrepo/CMakeLists.txt" ]]
cf_verify_repo testrepo "$CUTEFISH_SOURCE_DIR/testrepo"
git -C "$CUTEFISH_SOURCE_DIR/testrepo" remote set-url origin https://example.invalid/attacker.git
! cf_verify_repo testrepo "$CUTEFISH_SOURCE_DIR/testrepo" >/dev/null 2>&1

# A marked stale partial clone may be removed; an unknown directory is never
# removed or overwritten.
mkdir -p "$CUTEFISH_SOURCE_DIR/.another.clone.stale"
printf 'installer marker\n' > "$CUTEFISH_SOURCE_DIR/.another.clone.stale/.cutefish-installer-clone"
mkdir -p "$CUTEFISH_SOURCE_DIR/unknown"
printf 'keep\n' > "$CUTEFISH_SOURCE_DIR/unknown/user-data"
cf_clone_repo testrepo https://github.com/cutefishos/testrepo.git "$CUTEFISH_SOURCE_DIR/another"
[[ ! -e "$CUTEFISH_SOURCE_DIR/.another.clone.stale" ]]
[[ -f "$CUTEFISH_SOURCE_DIR/unknown/user-data" ]]

# A shallow source checkout can fast-forward after its history is deepened.
(
    set -Eeuo pipefail
    update_root="$TEST_ROOT/update-case"
    mkdir -p "$update_root/seed"
    git -C "$update_root/seed" init -q -b main
    git -C "$update_root/seed" config user.email installer-test@example.invalid
    git -C "$update_root/seed" config user.name installer-test
    printf 'first\n' > "$update_root/seed/source.txt"
    git -C "$update_root/seed" add source.txt
    git -C "$update_root/seed" commit -qm first
    git init --bare -q "$update_root/remote.git"
    git --git-dir="$update_root/remote.git" symbolic-ref HEAD refs/heads/main
    git -C "$update_root/seed" remote add origin "$update_root/remote.git"
    git -C "$update_root/seed" push -q -u origin main
    export TEST_REMOTE_URL="file://$update_root/remote.git"
    export HOME="$update_root/home"
    export CUTEFISH_WORKDIR="$update_root/workspace"
    export CUTEFISH_SOURCE_DIR="$CUTEFISH_WORKDIR/upstream"
    export CUTEFISH_BUILD_DIR="$CUTEFISH_WORKDIR/build"
    export CUTEFISH_STATE_DIR="$CUTEFISH_WORKDIR/state"
    export CUTEFISH_LOG_DIR="$CUTEFISH_WORKDIR/logs"
    mkdir -p "$HOME"
    source "$ROOT/scripts/lib/common.sh"
    source "$ROOT/scripts/lib/sources.sh"
    cf_prepare_workspace
    "$CF_REAL_GIT" clone --quiet --depth 1 "$TEST_REMOTE_URL" "$CUTEFISH_SOURCE_DIR"
    function cf_expected_repo_url() { printf '%s' "$TEST_REMOTE_URL"; }
    function cf_selected_repos() { CF_SELECTED_REPOS=(); }
    printf 'second\n' >> "$update_root/seed/source.txt"
    git -C "$update_root/seed" add source.txt
    git -C "$update_root/seed" commit -qm second
    git -C "$update_root/seed" push -q origin main
    [[ "$(git -C "$CUTEFISH_SOURCE_DIR" rev-parse --is-shallow-repository)" == true ]]
    cf_update_sources
    [[ "$(git -C "$CUTEFISH_SOURCE_DIR" rev-parse --is-shallow-repository)" == false ]]
    [[ "$(git -C "$CUTEFISH_SOURCE_DIR" log -1 --format=%s)" == second ]]
)

# No-snapshot rollback detection: an unrelated DM/default target must be left alone.
real_systemctl="$(command -v systemctl || true)"
systemctl() {
    case "${1:-}|${2:-}|${3:-}" in
        'is-enabled|cutefish-dm.service|') printf '%s\n' "${TEST_DM_ENABLED:-disabled}"; return 0 ;;
        'is-active|--quiet|cutefish-dm.service') [[ "${TEST_DM_ACTIVE:-0}" == 1 ]] ;;
        *) return 99 ;;
    esac
}
mkdir -p "$TEST_ROOT/systemd"
ln -s /usr/lib/systemd/system/sddm.service "$TEST_ROOT/systemd/display-manager.service"
! cf_cutefish_dm_transition_present "$TEST_ROOT/systemd/display-manager.service" cutefish-dm.service
ln -sfn /usr/lib/systemd/system/cutefish-dm.service "$TEST_ROOT/systemd/display-manager.service"
cf_cutefish_dm_transition_present "$TEST_ROOT/systemd/display-manager.service" cutefish-dm.service
rm -f "$TEST_ROOT/systemd/display-manager.service"
TEST_DM_ENABLED=enabled cf_cutefish_dm_transition_present "$TEST_ROOT/systemd/display-manager.service" cutefish-dm.service
TEST_DM_ENABLED=disabled TEST_DM_ACTIVE=0 cf_cutefish_dm_transition_present "$TEST_ROOT/systemd/display-manager.service" cutefish-dm.service && { echo "Unexpected Cutefish DM detection" >&2; exit 1; }
unset -f systemctl

# Missing-snapshot rollback is a no-op by default and changes target only by opt-in.
mkdir -p "$TEST_ROOT/rollback-systemd"
rollback_alias="$TEST_ROOT/rollback-systemd/display-manager.service"
ln -s /usr/lib/systemd/system/sddm.service "$rollback_alias"
TEST_DM_ENABLED=disabled TEST_DM_ACTIVE=0 TEST_DEFAULT_TARGET=graphical.target
systemctl() {
    case "${1:-}|${2:-}|${3:-}" in
        'is-enabled|cutefish-dm.service|') printf '%s\n' "${TEST_DM_ENABLED}"; return 0 ;;
        'is-active|--quiet|cutefish-dm.service') [[ "$TEST_DM_ACTIVE" == 1 ]] ;;
        'disable|--now|cutefish-dm.service') TEST_DM_ENABLED=disabled; TEST_DM_ACTIVE=0 ;;
        'set-default|multi-user.target|') TEST_DEFAULT_TARGET=multi-user.target ;;
        'daemon-reload||') return 0 ;;
        *) return 99 ;;
    esac
}
sudo() {
    if [[ "${1:-}" == systemctl ]]; then shift; systemctl "$@"; else command "$@"; fi
}
cf_rollback_without_snapshot "$rollback_alias" cutefish-dm.service 0
[[ "$TEST_DEFAULT_TARGET" == graphical.target && -L "$rollback_alias" ]]
ln -sfn /usr/lib/systemd/system/cutefish-dm.service "$rollback_alias"
TEST_DM_ENABLED=enabled
! cf_rollback_without_snapshot "$rollback_alias" cutefish-dm.service 0 >/dev/null 2>&1
[[ "$TEST_DEFAULT_TARGET" == graphical.target && -L "$rollback_alias" ]]
cf_rollback_without_snapshot "$rollback_alias" cutefish-dm.service 1
[[ "$TEST_DEFAULT_TARGET" == multi-user.target && ! -e "$rollback_alias" && ! -L "$rollback_alias" ]]
unset -f systemctl sudo
sudo() { command "$@"; }

# Rollback may only touch the Cutefish alias or the exact previous target; a
# user's later DM selection and a regular file must be preserved.
rollback_alias_test="$TEST_ROOT/rollback-alias-test"
ln -s /usr/lib/systemd/system/sddm.service "$rollback_alias_test"
cf_validate_rollback_alias_state "$rollback_alias_test" /usr/lib/systemd/system/sddm.service
! cf_validate_rollback_alias_state "$rollback_alias_test" /usr/lib/systemd/system/gdm.service >/dev/null 2>&1
ln -sfn /usr/lib/systemd/system/cutefish-dm.service "$rollback_alias_test"
cf_validate_rollback_alias_state "$rollback_alias_test" /usr/lib/systemd/system/sddm.service
systemctl() { [[ "${1:-}" == get-default ]] && printf '%s\n' "${TEST_DEFAULT_TARGET:-graphical.target}"; }
TEST_DEFAULT_TARGET=graphical.target cf_validate_rollback_default_target_state multi-user.target
TEST_DEFAULT_TARGET=multi-user.target cf_validate_rollback_default_target_state multi-user.target
! TEST_DEFAULT_TARGET=rescue.target cf_validate_rollback_default_target_state multi-user.target >/dev/null 2>&1
systemctl() {
    case "${1:-}|${2:-}|${3:-}" in
        'is-enabled|sddm.service|') printf '%s\n' "${TEST_PREVIOUS_ENABLED:-enabled}" ;;
        'is-active|--quiet|sddm.service') [[ "${TEST_PREVIOUS_ACTIVE:-1}" == 1 ]] ;;
        *) return 99 ;;
    esac
}
TEST_PREVIOUS_ENABLED=enabled TEST_PREVIOUS_ACTIVE=1 cf_dm_unit_state_matches sddm.service enabled yes
if TEST_PREVIOUS_ENABLED=disabled TEST_PREVIOUS_ACTIVE=0 cf_dm_unit_state_matches sddm.service enabled yes; then echo 'Incorrectly accepted disabled previous DM as enabled' >&2; exit 1; fi
TEST_PREVIOUS_ENABLED=disabled TEST_PREVIOUS_ACTIVE=0 cf_dm_unit_state_matches sddm.service disabled no
TEST_PREVIOUS_ENABLED=enabled TEST_PREVIOUS_ACTIVE=0 cf_dm_unit_state_matches sddm.service enabled yes 1
unset -f systemctl
rm -f "$rollback_alias_test"
printf 'user-managed\n' > "$rollback_alias_test"
! cf_validate_rollback_alias_state "$rollback_alias_test" /usr/lib/systemd/system/sddm.service >/dev/null 2>&1
rm -f "$rollback_alias_test"
cf_validate_rollback_alias_state "$rollback_alias_test" /usr/lib/systemd/system/sddm.service
grep -Fq 'sudo rm -f -- "$BACKUP"' "$ROOT/scripts/rollback.sh" || { echo 'Rollback must consume one-time snapshots after success' >&2; exit 1; }
grep -Fq 'cf_dm_unit_state_matches "$PREVIOUS_UNIT" "$PREVIOUS_ENABLED" "$PREVIOUS_ACTIVE"' "$ROOT/scripts/rollback.sh" || { echo 'Rollback must verify previous DM enable/active state' >&2; exit 1; }
grep -Fq 'cf_validate_rollback_alias_state "$ALIAS" "$PREVIOUS_ALIAS_TARGET"' "$ROOT/scripts/configure.sh" || { echo 'Configure must refuse stale DM snapshots after a user selection change' >&2; exit 1; }
grep -Fq 'cf_validate_rollback_default_target_state "$PREVIOUS_TARGET"' "$ROOT/scripts/configure.sh" || { echo 'Configure must refuse stale default-target snapshots' >&2; exit 1; }
grep -Fq 'cf_validate_rollback_default_target_state "$PREVIOUS_TARGET"' "$ROOT/scripts/rollback.sh" || { echo 'Rollback must refuse stale default-target snapshots' >&2; exit 1; }
# Uninstaller and ownership checks must never use live CMake build manifests.
if grep -Fq 'CUTEFISH_BUILD_DIR' "$ROOT/scripts/uninstall.sh"; then echo 'Uninstaller must not trust the live build directory for ownership' >&2; exit 1; fi

# Legacy journals have no staged fingerprints: current user data must be
# preserved unless the old backup is byte-for-byte still present (OLD) or a
# NEW destination is absent.
printf 'original\n' > "$TEST_ROOT/legacy-backup"
cp "$TEST_ROOT/legacy-backup" "$TEST_ROOT/legacy-current"
! cf_legacy_recovery_entry_is_ambiguous OLD "$TEST_ROOT/legacy-current" "$TEST_ROOT/legacy-backup"
printf 'user edit\n' > "$TEST_ROOT/legacy-current"
cf_legacy_recovery_entry_is_ambiguous OLD "$TEST_ROOT/legacy-current" "$TEST_ROOT/legacy-backup"
printf 'new file\n' > "$TEST_ROOT/legacy-new"
cf_legacy_recovery_entry_is_ambiguous NEW "$TEST_ROOT/legacy-new" "$TEST_ROOT/unused-backup"
! cf_legacy_recovery_entry_is_ambiguous NEW "$TEST_ROOT/missing-new" "$TEST_ROOT/unused-backup"

# No-journal recovery removes only empty transaction directories.
mkdir -m 0700 "$TEST_ROOT/empty-transaction"
cf_remove_empty_transaction_dir "$TEST_ROOT/empty-transaction"
[[ ! -e "$TEST_ROOT/empty-transaction" ]]
mkdir -m 0700 "$TEST_ROOT/nonempty-transaction"
printf 'preserve me\n' > "$TEST_ROOT/nonempty-transaction/user-data"
! cf_remove_empty_transaction_dir "$TEST_ROOT/nonempty-transaction"
[[ -f "$TEST_ROOT/nonempty-transaction/user-data" ]]

# Cumulative uninstall manifests retain removed/renamed files while current
# manifests remain exact for build-resume checks.
mkdir -p "$CUTEFISH_STATE_DIR/manifests"
printf '%s\n' /usr/bin/old-component /usr/lib/old-component.so > "$TEST_ROOT/old-manifest"
printf '%s\n' /usr/bin/new-component > "$TEST_ROOT/current-manifest"
cf_merge_owned_manifest "$TEST_ROOT/old-manifest" "$TEST_ROOT/current-manifest" "$CUTEFISH_STATE_DIR/manifests/merged.txt"
[[ "$(wc -l < "$CUTEFISH_STATE_DIR/manifests/merged.txt")" == 3 ]]
grep -Fxq /usr/bin/old-component "$CUTEFISH_STATE_DIR/manifests/merged.txt"
grep -Fxq /usr/bin/new-component "$CUTEFISH_STATE_DIR/manifests/merged.txt"

# Content fingerprints preserve user-modified files and ledger snapshots restore cleanly.
mkdir -p "$TEST_ROOT/ledger-files"
printf 'installer bytes\n' > "$TEST_ROOT/ledger-files/app"
ledger_path="$TEST_ROOT/ledger-files/app"
printf '%s\n' "$ledger_path" > "$TEST_ROOT/ledger-current.txt"
cf_validate_system_path() { [[ "$1" == "$TEST_ROOT"/* ]]; }
cf_update_ownership_ledger "$TEST_ROOT/ledger-current.txt" "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
original_fp="$(cf_path_fingerprint "$ledger_path")"
grep -Fq "$ledger_path"$'\t'"$original_fp" "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
printf 'user modified bytes\n' > "$ledger_path"
! [[ "$(cf_path_fingerprint "$ledger_path")" == "$original_fp" ]]
printf 'ledger backup test\n' > "$TEST_ROOT/old-ledger"
cp "$TEST_ROOT/old-ledger" "$TEST_ROOT/old-ledger.copy"
mkdir -m 0700 "$TEST_ROOT/ledger-transaction"
# Mock sudo as direct command execution (the suite runs in an isolated test tree).
sudo() { command "$@"; }
cp "$TEST_ROOT/old-ledger" "$TEST_ROOT/ledger-transaction/ownership.before.tsv"
chmod 0600 "$TEST_ROOT/ledger-transaction/ownership.before.tsv"
touch "$TEST_ROOT/ledger-transaction/OWNERSHIP_PRESENT"
chmod 0600 "$TEST_ROOT/ledger-transaction/OWNERSHIP_PRESENT"
printf 'new ledger contents\n' > "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
cf_restore_ownership_ledger "$TEST_ROOT/ledger-transaction"
cmp "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv" "$TEST_ROOT/old-ledger.copy"
rm -f "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
rm -f "$TEST_ROOT/ledger-transaction/OWNERSHIP_PRESENT" "$TEST_ROOT/ledger-transaction/ownership.before.tsv"
touch "$TEST_ROOT/ledger-transaction/OWNERSHIP_ABSENT"
chmod 0600 "$TEST_ROOT/ledger-transaction/OWNERSHIP_ABSENT"
cf_restore_ownership_ledger "$TEST_ROOT/ledger-transaction"
[[ ! -e "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv" ]]
touch "$TEST_ROOT/ledger-transaction/OWNERSHIP_PRESENT"
chmod 0600 "$TEST_ROOT/ledger-transaction/OWNERSHIP_PRESENT"
! cf_restore_ownership_ledger "$TEST_ROOT/ledger-transaction" >/dev/null 2>&1
unset -f sudo cf_validate_system_path

# Snapshot parser is tested without privilege by mocking only sudo stat/cat.
snapshot_dir="$TEST_ROOT/snapshot"
mkdir -m 0700 -p "$snapshot_dir"
snapshot="$snapshot_dir/display-manager.before-cutefish"
cat > "$snapshot" <<'SNAPSHOT'
PREVIOUS_UNIT=sddm.service
PREVIOUS_ENABLED=enabled
PREVIOUS_ACTIVE=yes
PREVIOUS_TARGET=graphical.target
PREVIOUS_ALIAS_TARGET=/usr/lib/systemd/system/sddm.service
SNAPSHOT
chmod 0600 "$snapshot"
sudo() {
    case "$1" in
        stat)
            path="${@: -1}"
            if [[ "$path" == "$snapshot_dir" ]]; then printf '0:700\n'; else printf '0:600\n'; fi ;;
        cat) shift; command cat "$@" ;;
        *) return 99 ;;
    esac
}
cf_read_dm_snapshot "$snapshot"
[[ "$PREVIOUS_UNIT" == sddm.service && "$PREVIOUS_ENABLED" == enabled && "$PREVIOUS_ACTIVE" == yes && "$PREVIOUS_TARGET" == graphical.target ]]
printf 'PREVIOUS_UNIT=sddm.service\nPREVIOUS_UNIT=gdm.service\nPREVIOUS_ENABLED=yes\nPREVIOUS_ACTIVE=no\nPREVIOUS_TARGET=graphical.target\nPREVIOUS_ALIAS_TARGET=/usr/lib/systemd/system/sddm.service\n' > "$snapshot"
! cf_read_dm_snapshot "$snapshot"
printf 'PREVIOUS_UNIT=sddm.service\nPREVIOUS_ENABLED=unknown\nPREVIOUS_ACTIVE=no\nPREVIOUS_TARGET=graphical.target\nPREVIOUS_ALIAS_TARGET=/usr/lib/systemd/system/sddm.service\n' > "$snapshot"
cf_read_dm_snapshot "$snapshot"

# The recovery code distinguishes committed installs from interrupted ones.
grep -Fq 'COMMITTED' "$ROOT/scripts/lib/safety.sh" || { echo 'Missing committed transaction marker' >&2; exit 1; }
grep -Fq '/var/lib/cutefish-cachyos-installer/transactions' "$ROOT/scripts/lib/safety.sh" || { echo 'Privileged transaction store is not outside the workspace' >&2; exit 1; }
grep -Fq 'CF_TRANSACTION_ROOT' "$ROOT/recover.sh" || { echo 'Recovery does not inspect the protected transaction store' >&2; exit 1; }
grep -Fq 'CUTEFISH_WORKDIR' "$ROOT/recover.sh" || { echo 'Recovery lost legacy workspace transaction support' >&2; exit 1; }
grep -Fq 'Cleaned committed transaction without reverting installed files' "$ROOT/recover.sh" || { echo 'Recovery does not protect committed installs' >&2; exit 1; }
grep -Fq 'cf_legacy_recovery_entry_is_ambiguous' "$ROOT/recover.sh" || { echo 'Legacy recovery must preserve ambiguous user-modified destinations' >&2; exit 1; }

# Persisted selections and explicit job limits are validated deterministically.
CUTEFISH_PROFILE=core
WITH_COMPUTER_USE=0
JOBS=1
cf_save_config
[[ -s "$CUTEFISH_STATE_DIR/install.conf" ]]
cf_acquire_lock
# Legitimate nested script must reuse the inherited open lock descriptor.
bash -c 'source "$ROOT/scripts/lib/common.sh"; cf_prepare_workspace; cf_acquire_lock'
if env CF_LOCK_HELD=1 CF_LOCK_FD=999 ROOT="$ROOT" HOME="$HOME" CUTEFISH_WORKDIR="$CUTEFISH_WORKDIR" CUTEFISH_SOURCE_DIR="$CUTEFISH_SOURCE_DIR" CUTEFISH_BUILD_DIR="$CUTEFISH_BUILD_DIR" CUTEFISH_STATE_DIR="$CUTEFISH_STATE_DIR" CUTEFISH_LOG_DIR="$CUTEFISH_LOG_DIR" bash -c 'source "$ROOT/scripts/lib/common.sh"; cf_prepare_workspace; cf_acquire_lock' >/dev/null 2>&1; then
    echo 'A forged inherited-lock descriptor unexpectedly bypassed the workspace lock' >&2
    exit 1
fi
if env -u CF_LOCK_HELD ROOT="$ROOT" HOME="$HOME" CUTEFISH_WORKDIR="$CUTEFISH_WORKDIR" CUTEFISH_SOURCE_DIR="$CUTEFISH_SOURCE_DIR" CUTEFISH_BUILD_DIR="$CUTEFISH_BUILD_DIR" CUTEFISH_STATE_DIR="$CUTEFISH_STATE_DIR" CUTEFISH_LOG_DIR="$CUTEFISH_LOG_DIR" bash -c 'source "$ROOT/scripts/lib/common.sh"; cf_prepare_workspace; cf_acquire_lock' >/dev/null 2>&1; then
    echo 'A second writer unexpectedly acquired the workspace lock' >&2
    exit 1
fi
if env -u CF_LOCK_HELD ROOT="$ROOT" HOME="$HOME" CUTEFISH_WORKDIR="$TEST_ROOT/other-workspace" CUTEFISH_SOURCE_DIR="$TEST_ROOT/other-workspace/upstream" CUTEFISH_BUILD_DIR="$TEST_ROOT/other-workspace/build" CUTEFISH_STATE_DIR="$TEST_ROOT/other-workspace/state" CUTEFISH_LOG_DIR="$TEST_ROOT/other-workspace/logs" bash -c 'source "$ROOT/scripts/lib/common.sh"; cf_prepare_workspace; cf_acquire_lock' >/dev/null 2>&1; then
    echo 'A second writer acquired the global lock using a different workspace' >&2
    exit 1
fi
[[ "$(stat -c '%u:%a:%h' "$HOME/.cutefish-cachyos-installer.global.lock")" == "$(id -u):600:1" ]]
printf '[ OK ] %s\n' 'Path traversal, non-destructive workspace, ownership collision, content ledger, global/workspace locks, package mapping, staging, symlink, special-file, archive-link, source-origin, clone, DM rollback, recovery and manifest tests passed'
TESTS

if [[ -x /usr/bin/ninja ]]; then
    ROOT="$ROOT" TEST_ROOT="$TEST_ROOT" HOME="$TEST_ROOT/home" CUTEFISH_WORKDIR="$TEST_ROOT/ninja-work" JOBS=1 bash -c '
        source "$ROOT/scripts/lib/common.sh"
        cf_prepare_workspace
        cf_prepare_ninja_wrapper
        [[ "$(command -v ninja)" == "$CUTEFISH_WORKDIR/bin/ninja" ]]
        ninja -j 99 --version >/dev/null
        grep -Fq "exec /usr/bin/ninja -j 1" "$CUTEFISH_WORKDIR/bin/ninja"
    '
    pass 'Ninja wrapper enforces the selected job cap'
fi

printf '\nAll static and isolated safety tests passed. No system files or packages were changed.\n'
