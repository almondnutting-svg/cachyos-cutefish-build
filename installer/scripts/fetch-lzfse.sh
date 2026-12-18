#!/usr/bin/env bash
# Unprivileged build and validated staging of lzfse 1.0 (required by filemanager).
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/safety.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/archive.sh"

cf_require_nonroot
cf_validate_config
cf_prepare_workspace
cf_acquire_lock
cf_init_log fetch-lzfse
cf_trap_errors
cf_supported_arch
for cmd in curl tar make clang python3; do cf_require "$cmd"; done
cf_require_sudo

VERSION=1.0
ARCHIVE="lzfse-${VERSION}.tar.gz"
SOURCE_URL="https://github.com/lzfse/lzfse/archive/refs/tags/${ARCHIVE}"
EXPECTED_SHA256='cf85f373f09e9177c0b21dbfbb427efaedc02d035d2aade65eb58a3cbf9ad267'

BOOTSTRAP="$CUTEFISH_WORKDIR/lzfse-bootstrap"
MANIFEST="$(cf_manifest_path lzfse)"
CURRENT_MANIFEST="$(cf_current_manifest_path lzfse)"
LEGACY_MANIFEST="$(cf_legacy_manifest_path lzfse)"

# If an Arch/AUR lzfse package (or verified installer build) already provides
# lzfse.h and liblzfse, do not replace it.
if [[ -f /usr/include/lzfse.h ]] && { [[ -s /usr/lib/liblzfse.a ]] || [[ -s /usr/lib/liblzfse.so ]]; }; then
    if cf_path_is_pacman_owned /usr/include/lzfse.h; then
        cf_log 'lzfse is already provided by a pacman-installed package; skipping bootstrap.'
        exit 0
    fi
    if [[ -f "$CUTEFISH_WORKDIR/lzfse-installed.version" && "$(<"$CUTEFISH_WORKDIR/lzfse-installed.version")" == "$VERSION" ]] && \
       cf_manifest_all_present "$CURRENT_MANIFEST"; then
        cf_log "Verified lzfse $VERSION already installed; skipping bootstrap."
        exit 0
    fi
fi

if [[ -e "$BOOTSTRAP" || -L "$BOOTSTRAP" ]]; then
    [[ -d "$BOOTSTRAP" && ! -L "$BOOTSTRAP" ]] || cf_die "Bootstrap path must be a real directory: $BOOTSTRAP"
    [[ "$(stat -c '%u:%a' -- "$BOOTSTRAP")" == "$(id -u):700" ]] || cf_die "Existing bootstrap directory must already be user-owned mode 0700: $BOOTSTRAP"
else
    mkdir -m 0700 -- "$BOOTSTRAP"
fi
mkdir -p -- "$(dirname -- "$MANIFEST")"
cd "$BOOTSTRAP"

EXTRACT_DIR=''
STAGE=''
cf_cleanup_lzfse_dirs() {
    local status=$? candidate resolved allowed
    trap - EXIT
    for candidate in "${EXTRACT_DIR:-}" "${STAGE:-}"; do
        [[ -n "$candidate" && -d "$candidate" && ! -L "$candidate" ]] || continue
        [[ "$(stat -c '%u' -- "$candidate" 2>/dev/null || true)" == "$(id -u)" ]] || continue
        resolved="$(realpath -m -- "$candidate" 2>/dev/null || true)"
        allowed=0
        if [[ "$candidate" == "$BOOTSTRAP"/.lzfse-extract.* && "$resolved" == "$BOOTSTRAP"/.lzfse-extract.* ]]; then allowed=1; fi
        if [[ "$candidate" == "$BOOTSTRAP"/.lzfse-stage.* && "$resolved" == "$BOOTSTRAP"/.lzfse-stage.* ]]; then allowed=1; fi
        (( allowed )) && rm -rf -- "$candidate"
    done
    exit "$status"
}
trap cf_cleanup_lzfse_dirs EXIT

if [[ -f "$ARCHIVE" ]]; then
    actual_sha="$(sha256sum -- "$ARCHIVE" | awk '{print $1}')"
    if [[ "$actual_sha" != "$EXPECTED_SHA256" ]]; then
        cf_warn "Cached $ARCHIVE failed SHA-256 verification; refetching."
        rm -f -- "$ARCHIVE"
    fi
fi

if [[ ! -f "$ARCHIVE" ]]; then
    tmp_dl="${ARCHIVE}.part.$$"
    rm -f -- "$tmp_dl"
    cf_log "Fetching pinned lzfse $VERSION archive from upstream."
    curl -fL --retry 4 --retry-delay 2 --retry-connrefused -o "$tmp_dl" "$SOURCE_URL"
    mv -f -- "$tmp_dl" "$ARCHIVE"
    actual_sha="$(sha256sum -- "$ARCHIVE" | awk '{print $1}')"
    [[ "$actual_sha" == "$EXPECTED_SHA256" ]] || cf_die "SHA-256 mismatch for $ARCHIVE: expected $EXPECTED_SHA256, got $actual_sha"
fi

cf_check_tar_paths "$ARCHIVE"
EXTRACT_DIR="$(mktemp -d "$BOOTSTRAP/.lzfse-extract.XXXXXX")"
tar -xzf "$ARCHIVE" -C "$EXTRACT_DIR"
SRC_DIR="$EXTRACT_DIR/lzfse-lzfse-${VERSION}"
[[ -d "$SRC_DIR" && -f "$SRC_DIR/Makefile" && -f "$SRC_DIR/src/lzfse.h" ]] || cf_die 'Extracted lzfse source layout is unexpected.'

cf_log "Building lzfse $VERSION with ${JOBS} job(s)."
(
    cd "$SRC_DIR"
    sed -i 's/^CFLAGS[[:space:]]*:=/CFLAGS +=/' Makefile
    make -j"$JOBS" CC=clang CFLAGS="-O2 -fPIC"
)

[[ -s "$SRC_DIR/build/bin/liblzfse.a" && -x "$SRC_DIR/build/bin/lzfse" ]] || cf_die 'lzfse build did not produce expected outputs.'

STAGE="$(mktemp -d "$BOOTSTRAP/.lzfse-stage.XXXXXX")"
install -d -m 0755 -- "$STAGE/usr/bin" "$STAGE/usr/include" "$STAGE/usr/lib" "$STAGE/usr/share/licenses/lzfse"
install -m 0755 -- "$SRC_DIR/build/bin/lzfse" "$STAGE/usr/bin/lzfse"
install -m 0644 -- "$SRC_DIR/src/lzfse.h" "$STAGE/usr/include/lzfse.h"
install -m 0644 -- "$SRC_DIR/build/bin/liblzfse.a" "$STAGE/usr/lib/liblzfse.a"
install -m 0644 -- "$SRC_DIR/LICENSE" "$STAGE/usr/share/licenses/lzfse/LICENSE"

cf_validate_stage "$STAGE" || cf_die 'lzfse stage failed safety validation.'
cat > "$BOOTSTRAP/install_manifest.txt" <<'MANIFEST'
/usr/bin/lzfse
/usr/include/lzfse.h
/usr/lib/liblzfse.a
/usr/share/licenses/lzfse/LICENSE
MANIFEST

cf_install_staged_manifest "$STAGE" "$BOOTSTRAP/install_manifest.txt" || cf_die 'Validated lzfse staging transaction failed.'
install -m 0600 -- "$BOOTSTRAP/install_manifest.txt" "$CURRENT_MANIFEST"
cf_merge_owned_manifest "$LEGACY_MANIFEST" "$MANIFEST" "$MANIFEST" || cf_die 'Could not migrate legacy lzfse manifest.'
cf_merge_owned_manifest "$MANIFEST" "$CURRENT_MANIFEST" "$MANIFEST" || cf_die 'Could not update cumulative lzfse uninstall manifest.'

printf '%s\n' "$VERSION" > "$CUTEFISH_WORKDIR/lzfse-installed.version"
chmod 0600 "$CUTEFISH_WORKDIR/lzfse-installed.version"
rm -rf -- "$EXTRACT_DIR" "$STAGE"
EXTRACT_DIR=''
STAGE=''
cf_log "Verified and installed lzfse $VERSION."
