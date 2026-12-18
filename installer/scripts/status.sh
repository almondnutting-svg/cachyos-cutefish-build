#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
cf_prepare_workspace
cf_init_log status

printf 'Cutefish CachyOS Installer status\n'
printf 'Workspace: %s\nProfile: %s | Jobs: %s | Computer Use: %s\n' "$CUTEFISH_WORKDIR" "$CUTEFISH_PROFILE" "$JOBS" "$WITH_COMPUTER_USE"
printf '\nOfficial source checkouts:\n'
if [[ -d "$CUTEFISH_SOURCE_DIR" ]]; then
    while IFS= read -r -d '' gitdir; do
        repo="$(dirname -- "$gitdir")"
        commit="$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || printf 'invalid')"
        origin="$(git -C "$repo" remote get-url origin 2>/dev/null || printf 'no-origin')"
        printf '  %-30s %-12s %s\n' "$(basename -- "$repo")" "$commit" "$origin"
    done < <(find "$CUTEFISH_SOURCE_DIR" -mindepth 2 -maxdepth 2 -type d -name .git -print0 | sort -z)
else printf '  (not cloned)\n'; fi
printf '\nInstalled component fingerprints:\n'
shopt -s nullglob
markers=("$CUTEFISH_STATE_DIR"/*.fingerprint)
if (( ${#markers[@]} )); then for marker in "${markers[@]}"; do printf '  %s\n' "$(basename -- "$marker")"; done; else printf '  (none)\n'; fi
printf '\nRecorded install manifests:\n'
manifests=("$CUTEFISH_STATE_DIR"/manifests/*.install_manifest.txt)
printf '  %d manifest(s)\n' "${#manifests[@]}"
printf '\nDisplay manager:\n'
systemctl is-enabled cutefish-dm.service 2>/dev/null || true
systemctl is-active cutefish-dm.service 2>/dev/null || true
