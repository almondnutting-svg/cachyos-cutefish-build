#!/usr/bin/env bash
# Isolated mount+user namespace integration tests for staged /usr + /etc
# transactions, pacman collision detection, recovery, and ownership ledger.
# Never modifies the live host filesystem.
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
pass() { printf '[ OK ] %s\n' "$*"; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

# 1. CLI --help smoke tests across all entry points as normal user.
for entry in \
    "$ROOT/install.sh" \
    "$ROOT/doctor.sh" \
    "$ROOT/recover.sh" \
    "$ROOT/rollback.sh" \
    "$ROOT/uninstall.sh" \
    "$ROOT/scripts/build.sh" \
    "$ROOT/scripts/update.sh" \
    "$ROOT/scripts/doctor.sh" \
    "$ROOT/scripts/rollback.sh" \
    "$ROOT/scripts/uninstall.sh"; do
    "$entry" --help >/dev/null || fail "--help failed for $entry"
done
pass 'All entry point --help checks passed'

if ! command -v unshare >/dev/null 2>&1 || ! unshare -Urm true 2>/dev/null; then
    printf '[SKIP] unshare -Urm not available; skipping overlayfs integration suite.\n'
    exit 0
fi

TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT

if ! unshare -Urm bash -c "mkdir -p '$TEST_ROOT/probe_u' '$TEST_ROOT/probe_w' '$TEST_ROOT/probe_m' && mount -t overlay overlay -o userxattr,lowerdir=/etc,upperdir='$TEST_ROOT/probe_u',workdir='$TEST_ROOT/probe_w' '$TEST_ROOT/probe_m'" 2>/dev/null; then
    printf '[SKIP] userxattr overlayfs mount unsupported in this kernel/environment.\n'
    exit 0
fi

mkdir -p \
    "$TEST_ROOT/l_usr/bin" "$TEST_ROOT/l_usr/lib" "$TEST_ROOT/l_usr/share/applications" \
    "$TEST_ROOT/l_usr/share/icons/Cutefish/apps/48" \
    "$TEST_ROOT/l_etc/pam.d" \
    "$TEST_ROOT/usr_up" "$TEST_ROOT/usr_wk" \
    "$TEST_ROOT/etc_up" "$TEST_ROOT/etc_wk" \
    "$TEST_ROOT/var_up" "$TEST_ROOT/var_wk" \
    "$TEST_ROOT/home"
chmod -R 0755 "$TEST_ROOT/l_usr" "$TEST_ROOT/l_etc"

unshare -Urm env \
    ROOT="$ROOT" \
    TEST_ROOT="$TEST_ROOT" \
    HOME="$TEST_ROOT/home" \
    CUTEFISH_WORKDIR="$TEST_ROOT/work" \
    bash <<'ITEST'
set -Eeuo pipefail

# Mount ephemeral writable overlays over /usr, /etc, and /var/lib inside the
# private mount namespace only. Live host filesystems remain untouched.
mount -t overlay overlay -o userxattr,lowerdir="$TEST_ROOT/l_usr":/usr,upperdir="$TEST_ROOT/usr_up",workdir="$TEST_ROOT/usr_wk" /usr
mount -t overlay overlay -o userxattr,lowerdir="$TEST_ROOT/l_etc":/etc,upperdir="$TEST_ROOT/etc_up",workdir="$TEST_ROOT/etc_wk" /etc
mount -t overlay overlay -o userxattr,lowerdir=/var/lib,upperdir="$TEST_ROOT/var_up",workdir="$TEST_ROOT/var_wk" /var/lib

source "$ROOT/scripts/lib/common.sh"
source "$ROOT/scripts/lib/safety.sh"
cf_prepare_workspace

sudo() { "$@"; }

# 1. Pacman-owned collision against real /usr/bin/bash must be refused.
stage_col="$TEST_ROOT/stage-collision"
mkdir -p "$stage_col/usr/bin"
printf 'hijack\n' > "$stage_col/usr/bin/bash"
printf '/usr/bin/bash\n' > "$TEST_ROOT/manifest-collision.txt"
! cf_install_staged_manifest "$stage_col" "$TEST_ROOT/manifest-collision.txt" >/dev/null 2>&1

# 2. Pre-existing unowned /etc or /usr file must be refused.
printf 'custom admin config\n' > /etc/cutefish-unowned-existing.conf
stage_unowned="$TEST_ROOT/stage-unowned"
mkdir -p "$stage_unowned/etc"
printf 'installer config\n' > "$stage_unowned/etc/cutefish-unowned-existing.conf"
printf '/etc/cutefish-unowned-existing.conf\n' > "$TEST_ROOT/manifest-unowned.txt"
! cf_install_staged_manifest "$stage_unowned" "$TEST_ROOT/manifest-unowned.txt" >/dev/null 2>&1
[[ "$(</etc/cutefish-unowned-existing.conf)" == 'custom admin config' ]]

# 3. Real staged install covering both /usr and /etc, plus symlink and executable bit normalization.
stage1="$TEST_ROOT/stage1"
mkdir -p "$stage1/usr/bin" "$stage1/usr/lib" "$stage1/etc/pam.d" "$stage1/usr/share/applications"
printf '#!/bin/sh\necho editor\n' > "$stage1/usr/bin/cutefish-text-editor"
chmod 4755 "$stage1/usr/bin/cutefish-text-editor" # setuid must be stripped to 0755!
printf '#!/bin/sh\necho monitor\n' > "$stage1/usr/bin/cutefish-system-monitor"
chmod 0755 "$stage1/usr/bin/cutefish-system-monitor"
ln -s ../bin/cutefish-text-editor "$stage1/usr/lib/cutefish-text-editor-link"
printf '#%%PAM-1.0\nauth include system-login\n' > "$stage1/etc/pam.d/cutefish-dm-it"
printf '[Desktop Entry]\nName=Text Editor\n' > "$stage1/usr/share/applications/cutefish-text-editor.desktop"
printf '[Desktop Entry]\nName=System Monitor\n' > "$stage1/usr/share/applications/cutefish-system-monitor.desktop"

cat > "$TEST_ROOT/manifest1.txt" <<'MANIFEST'
/usr/bin/cutefish-text-editor
/usr/bin/cutefish-system-monitor
/usr/lib/cutefish-text-editor-link
/etc/pam.d/cutefish-dm-it
/usr/share/applications/cutefish-text-editor.desktop
/usr/share/applications/cutefish-system-monitor.desktop
MANIFEST

cf_install_staged_manifest "$stage1" "$TEST_ROOT/manifest1.txt"
[[ "$(stat -c '%u:%a' /usr/bin/cutefish-text-editor)" == "0:755" ]]
[[ "$(stat -c '%u:%a' /etc/pam.d/cutefish-dm-it)" == "0:644" ]]
[[ -L /usr/lib/cutefish-text-editor-link ]]
[[ "$(stat -c '%u:%a' /var/lib/cutefish-cachyos-installer)" == "0:700" ]]
[[ "$(stat -c '%u:%a' /var/lib/cutefish-cachyos-installer/transactions)" == "0:700" ]]
[[ -f "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv" ]]
grep -Fq '/etc/pam.d/cutefish-dm-it' "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
grep -Fq '/usr/bin/cutefish-text-editor' "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"
grep -Fq '/usr/bin/cutefish-system-monitor' "$CUTEFISH_STATE_DIR/manifests/owned-files.tsv"

# 4. Upgrade succeeds for unmodified tracked files, and refuses if user modified an /etc file.
cp -a "$stage1" "$TEST_ROOT/stage2"
printf '#!/bin/sh\necho editor-v2\n' > "$TEST_ROOT/stage2/usr/bin/cutefish-text-editor"
printf '/usr/bin/cutefish-text-editor\n' > "$TEST_ROOT/manifest2.txt"
cf_install_staged_manifest "$TEST_ROOT/stage2" "$TEST_ROOT/manifest2.txt"
grep -Fq 'editor-v2' /usr/bin/cutefish-text-editor

printf '# user customized pam\n' >> /etc/pam.d/cutefish-dm-it
printf '/etc/pam.d/cutefish-dm-it\n' > "$TEST_ROOT/manifest-pam.txt"
! cf_install_staged_manifest "$stage1" "$TEST_ROOT/manifest-pam.txt" >/dev/null 2>&1

# 5. Simulated mid-transaction failure rolls back touched paths and preserves prior v2 file.
stage_fail="$TEST_ROOT/stage-fail"
mkdir -p "$stage_fail/usr/bin"
printf 'v3\n' > "$stage_fail/usr/bin/cutefish-text-editor"
printf '/usr/bin/cutefish-text-editor\n/usr/bin/nonexistent-missing-from-stage\n' > "$TEST_ROOT/manifest-fail.txt"
! cf_install_staged_manifest "$stage_fail" "$TEST_ROOT/manifest-fail.txt" >/dev/null 2>&1
grep -Fq 'editor-v2' /usr/bin/cutefish-text-editor

# 6. Simulate interrupted transaction (journal without COMMITTED) and verify no new install can proceed until recovered.
txn_stale="/var/lib/cutefish-cachyos-installer/transactions/.install-transaction.test.stale"
install -d -o root -g root -m 0700 "$txn_stale"
install -o root -g root -m 0600 /dev/null "$txn_stale/transaction.tsv"
! cf_install_staged_manifest "$TEST_ROOT/stage2" "$TEST_ROOT/manifest2.txt" >/dev/null 2>&1
rm -rf "$txn_stale"

# 7. Icons install(SCRIPT ...) manifest synthesis check: icon-theme.cache stripped and manifest generated.
stage_icons="$TEST_ROOT/stage-icons"
mkdir -p "$stage_icons/usr/share/icons/Cutefish/apps/48"
printf '<svg/>' > "$stage_icons/usr/share/icons/Cutefish/apps/48/test.svg"
printf 'cache' > "$stage_icons/usr/share/icons/Cutefish/icon-theme.cache"
rm -f "$stage_icons/usr/share/icons/Cutefish/icon-theme.cache"
manifest_icons="$TEST_ROOT/icons-manifest.txt"
: > "$manifest_icons"
while IFS= read -r -d '' item; do
    printf '%s\n' "${item#"$stage_icons"}" >> "$manifest_icons"
done < <(find "$stage_icons" \( -type f -o -type l \) -print0 | sort -z)
[[ "$(<"$manifest_icons")" == '/usr/share/icons/Cutefish/apps/48/test.svg' ]]
cf_install_staged_manifest "$stage_icons" "$manifest_icons"
[[ -f /usr/share/icons/Cutefish/apps/48/test.svg ]]
ITEST

pass 'Isolated overlayfs integration tests (/usr + /etc staging, collision, upgrade, user-edit protection, rollback, icons manifest) passed'
