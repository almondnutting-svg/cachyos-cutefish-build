#!/usr/bin/env bash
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
cf_init_log fetch-ghostty-vt
cf_trap_errors
cf_supported_arch
for cmd in curl minisign tar xz make python3; do cf_require "$cmd"; done
cf_require_sudo

VERSION=1.0.1
ZIG_VERSION=0.17.1
ZIG_PUBLIC_KEY='RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U'
GHOSTTY_PUBLIC_KEY='RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV'
BOOTSTRAP="$CUTEFISH_WORKDIR/ghostty-vt-bootstrap"
MANIFEST="$(cf_manifest_path libghostty-vt)"
CURRENT_MANIFEST="$(cf_current_manifest_path libghostty-vt)"
LEGACY_MANIFEST="$(cf_legacy_manifest_path libghostty-vt)"
if [[ -L "$BOOTSTRAP" || ( -e "$BOOTSTRAP" && ! -d "$BOOTSTRAP" ) ]]; then
    cf_die "Bootstrap path must be a real directory: $BOOTSTRAP"
fi
if [[ -e "$BOOTSTRAP" || -L "$BOOTSTRAP" ]]; then
    [[ -d "$BOOTSTRAP" && ! -L "$BOOTSTRAP" ]] || cf_die "Bootstrap path must be a real directory: $BOOTSTRAP"
    [[ "$(stat -c '%u:%a' -- "$BOOTSTRAP")" == "$(id -u):700" ]] || cf_die "Existing bootstrap directory must already be user-owned mode 0700; refusing to change its permissions: $BOOTSTRAP"
else
    mkdir -m 0700 -- "$BOOTSTRAP"
fi
mkdir -p -- "$(dirname -- "$MANIFEST")"
cd "$BOOTSTRAP"

ZIG_TMP=''
EXTRACT_DIR=''
STAGE=''
cf_cleanup_temporary_build_dirs() {
    local status=$? candidate resolved allowed
    trap - EXIT
    for candidate in "${ZIG_TMP:-}" "${EXTRACT_DIR:-}" "${STAGE:-}"; do
        [[ -n "$candidate" && -d "$candidate" && ! -L "$candidate" ]] || continue
        [[ "$(stat -c '%u' -- "$candidate" 2>/dev/null || true)" == "$(id -u)" ]] || continue
        resolved="$(realpath -m -- "$candidate" 2>/dev/null || true)"
        allowed=0
        if [[ "$candidate" == "$BOOTSTRAP"/.zig-"$ZIG_VERSION".* && "$resolved" == "$BOOTSTRAP"/.zig-"$ZIG_VERSION".* ]]; then allowed=1; fi
        if [[ "$candidate" == "$BOOTSTRAP"/.ghostty-extract.* && "$resolved" == "$BOOTSTRAP"/.ghostty-extract.* ]]; then allowed=1; fi
        if [[ "$candidate" == "$BOOTSTRAP"/.ghostty-stage.* && "$resolved" == "$BOOTSTRAP"/.ghostty-stage.* ]]; then allowed=1; fi
        (( allowed )) && rm -rf -- "$candidate"
    done
    exit "$status"
}
trap cf_cleanup_temporary_build_dirs EXIT

version_file="$CUTEFISH_WORKDIR/ghostty-vt-installed.version"
installed_ver=''
[[ -f "$version_file" ]] && installed_ver="$(<"$version_file")"
if [[ "$installed_ver" == "$VERSION" ]] && \
   [[ -s /usr/lib/cutefish-ghostty-vt/libghostty-vt.a ]] && \
   [[ -f /usr/share/pkgconfig/cutefish-ghostty-vt.pc ]] && \
   [[ -d /usr/include/cutefish-ghostty-vt ]] && \
   cf_manifest_all_present "$CURRENT_MANIFEST"; then
    pc_ver="$(pkg-config --define-variable=prefix=/usr --modversion cutefish-ghostty-vt 2>/dev/null || true)"
    if [[ "$pc_ver" == "$VERSION" ]]; then
        cf_log "Verified libghostty-vt $VERSION already installed; skipping bootstrap."
        exit 0
    fi
fi

cf_download() {
    local url="$1" destination="$2" temporary
    temporary="${destination}.part.$$"
    rm -f -- "$temporary"
    curl -fL --retry 4 --retry-delay 2 --retry-connrefused -o "$temporary" "$url"
    mv -f -- "$temporary" "$destination"
}

cf_verify_or_refetch() {
    local url_base="$1" archive="$2" public_key="$3"
    if [[ -f "$archive" && -f "${archive}.minisig" ]] && \
       minisign -Vm "$archive" -x "${archive}.minisig" -P "$public_key" >/dev/null 2>&1; then
        cf_log "Cached publisher signature verified: $archive"
        return 0
    fi
    cf_warn "Fetching or repairing signed archive: $archive"
    rm -f -- "$archive" "${archive}.minisig"
    cf_download "${url_base}/${archive}" "$archive"
    cf_download "${url_base}/${archive}.minisig" "${archive}.minisig"
    minisign -Vm "$archive" -x "${archive}.minisig" -P "$public_key" || cf_die "Signature verification failed for $archive."
}

zig_archive="zig-$(uname -m)-linux-${ZIG_VERSION}.tar.xz"
ZIG_DIR="$BOOTSTRAP/zig-${ZIG_VERSION}"
ZIG="$ZIG_DIR/zig"
if [[ -e "$ZIG_DIR" || -L "$ZIG_DIR" ]]; then
    [[ -d "$ZIG_DIR" && ! -L "$ZIG_DIR" ]] || cf_die "Cached Zig directory is not a real directory: $ZIG_DIR"
    [[ "$(stat -c '%u:%a' -- "$ZIG_DIR")" == "$(id -u):700" ]] || cf_die "Cached Zig directory must be owned by the current user with mode 0700: $ZIG_DIR"
    [[ -f "$ZIG_DIR/.cutefish-zig-cache" && ! -L "$ZIG_DIR/.cutefish-zig-cache" && "$(<"$ZIG_DIR/.cutefish-zig-cache")" == "$ZIG_VERSION" ]] || cf_die "Existing Zig directory is not a verified installer-managed cache; preserving it: $ZIG_DIR"
    [[ -f "$ZIG" && ! -L "$ZIG" && -x "$ZIG" ]] || cf_die "Installer-managed Zig cache is incomplete or unsafe; inspect it manually: $ZIG_DIR"
else
    cf_verify_or_refetch "https://ziglang.org/download/${ZIG_VERSION}" "$zig_archive" "$ZIG_PUBLIC_KEY"
    cf_check_tar_paths "$zig_archive"
    ZIG_TMP="$(mktemp -d "$BOOTSTRAP/.zig-${ZIG_VERSION}.XXXXXX")"
    if ! tar -xJf "$zig_archive" --strip-components=1 -C "$ZIG_TMP"; then
        cf_die 'Could not extract the verified Zig archive.'
    fi
    [[ -f "$ZIG_TMP/zig" && ! -L "$ZIG_TMP/zig" && -x "$ZIG_TMP/zig" ]] || {
        cf_die 'Verified Zig archive did not contain a regular executable compiler.'
    }
    printf '%s\n' "$ZIG_VERSION" > "$ZIG_TMP/.cutefish-zig-cache"
    chmod 0600 "$ZIG_TMP/.cutefish-zig-cache"
    mv -- "$ZIG_TMP" "$ZIG_DIR"
    ZIG_TMP=''
fi
zig_detected="$("$ZIG" version)"
[[ "$zig_detected" == "$ZIG_VERSION" ]] || cf_die "Cached Zig compiler version mismatch: expected $ZIG_VERSION, found $zig_detected. Inspect $ZIG_DIR before retrying."

BASE="https://release.files.ghostty.org/libghostty-vt/${VERSION}"
for archive in "libghostty-vt-${VERSION}.tar.gz" "libghostty-vt-${VERSION}-deps.tar.gz"; do
    cf_verify_or_refetch "$BASE" "$archive" "$GHOSTTY_PUBLIC_KEY"
    cf_check_tar_paths "$archive"
done
EXTRACT_DIR="$(mktemp -d "$BOOTSTRAP/.ghostty-extract.XXXXXX")"
SOURCE_DIR="$EXTRACT_DIR/libghostty-vt-${VERSION}"
DEPS_DIR="$EXTRACT_DIR/libghostty-vt-${VERSION}-deps"
if ! tar -xzf "libghostty-vt-${VERSION}.tar.gz" -C "$EXTRACT_DIR" || \
   ! tar -xzf "libghostty-vt-${VERSION}-deps.tar.gz" -C "$EXTRACT_DIR"; then
    rm -rf -- "$EXTRACT_DIR"
    cf_die 'Could not extract the verified libghostty-vt source/dependency archives.'
fi
[[ -d "$SOURCE_DIR" && ! -L "$SOURCE_DIR" && -d "$DEPS_DIR" && ! -L "$DEPS_DIR" ]] || {
    rm -rf -- "$EXTRACT_DIR"
    cf_die 'Signed archives did not extract the expected source/dependency directories.'
}

cf_log "Building libghostty-vt $VERSION with Zig $ZIG_VERSION (${JOBS} job(s))."
STAGE="$(mktemp -d "$BOOTSTRAP/.ghostty-stage.XXXXXX")"
ZIG_CACHE="$BOOTSTRAP/zig-global-cache-cutefish-0.2.0"
ZIG_CACHE_MARKER="$ZIG_CACHE/.cutefish-zig-global-cache"
if [[ -e "$ZIG_CACHE" || -L "$ZIG_CACHE" ]]; then
    [[ -d "$ZIG_CACHE" && ! -L "$ZIG_CACHE" ]] || cf_die "Zig global cache path must be a real directory: $ZIG_CACHE"
    [[ "$(stat -c '%u:%a' -- "$ZIG_CACHE")" == "$(id -u):700" ]] || cf_die "Existing Zig global cache must be user-owned mode 0700: $ZIG_CACHE"
    [[ -f "$ZIG_CACHE_MARKER" && ! -L "$ZIG_CACHE_MARKER" && "$(stat -c '%u:%a' -- "$ZIG_CACHE_MARKER")" == "$(id -u):600" && "$(<"$ZIG_CACHE_MARKER")" == cutefish-zig-global-cache-v1 ]] || cf_die "Existing Zig cache has no valid installer ownership marker; preserving it: $ZIG_CACHE"
else
    mkdir -m 0700 -- "$ZIG_CACHE"
    printf 'cutefish-zig-global-cache-v1\n' > "$ZIG_CACHE_MARKER"
    chmod 0600 -- "$ZIG_CACHE_MARKER"
fi
(
    cd "$SOURCE_DIR"
    ZIG_GLOBAL_CACHE_DIR="$ZIG_CACHE" DESTDIR="$STAGE" "$ZIG" build \
        "-j${JOBS}" \
        --prefix /usr \
        --prefix-lib-dir lib/cutefish-ghostty-vt \
        --prefix-include-dir include/cutefish-ghostty-vt \
        --system "$DEPS_DIR" \
        -Doptimize=ReleaseFast
)

LIB="$STAGE/usr/lib/cutefish-ghostty-vt/libghostty-vt.a"
HEADERS="$STAGE/usr/include/cutefish-ghostty-vt"
[[ -s "$LIB" && -d "$HEADERS" ]] || cf_die 'libghostty-vt staging output is incomplete.'

PC="$STAGE/usr/share/pkgconfig/cutefish-ghostty-vt.pc"
mkdir -p -- "$(dirname -- "$PC")"
cat > "$PC" <<PC
libdir=/usr/lib/cutefish-ghostty-vt
includedir=/usr/include/cutefish-ghostty-vt

Name: cutefish-ghostty-vt
Description: libghostty-vt, static, for building Cutefish
Version: ${VERSION}
Cflags: -I\${includedir} -DGHOSTTY_STATIC
Libs: -L\${libdir} -lghostty-vt -lm
PC

cf_validate_stage "$STAGE" || cf_die 'libghostty-vt stage contains an unsafe path or symlink.'
paths=(/usr/lib/cutefish-ghostty-vt/libghostty-vt.a)
while IFS= read -r -d '' header; do
    rel="${header#"$STAGE"}"
    paths+=("$rel")
done < <(find "$HEADERS" \( -type f -o -type l \) -print0 | sort -z)
paths+=(/usr/share/pkgconfig/cutefish-ghostty-vt.pc)
printf '%s\n' "${paths[@]}" > "$BOOTSTRAP/install_manifest.txt"
cf_install_staged_manifest "$STAGE" "$BOOTSTRAP/install_manifest.txt" || cf_die 'Validated libghostty-vt staging transaction failed.'
install -m 0600 -- "$BOOTSTRAP/install_manifest.txt" "$CURRENT_MANIFEST"
cf_merge_owned_manifest "$LEGACY_MANIFEST" "$MANIFEST" "$MANIFEST" || cf_die 'Could not migrate the legacy libghostty-vt manifest.'
cf_merge_owned_manifest "$MANIFEST" "$CURRENT_MANIFEST" "$MANIFEST" || cf_die 'Could not update the cumulative libghostty-vt uninstall manifest.'

export PKG_CONFIG_PATH="/usr/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
pc_ver="$(pkg-config --modversion cutefish-ghostty-vt 2>/dev/null || true)"
[[ "$pc_ver" == "$VERSION" ]] || cf_die 'Installed pkg-config metadata failed verification.'
printf '%s\n' "$VERSION" > "$CUTEFISH_WORKDIR/ghostty-vt-installed.version"
chmod 0600 "$CUTEFISH_WORKDIR/ghostty-vt-installed.version"
rm -rf -- "$EXTRACT_DIR" "$STAGE"
EXTRACT_DIR=''
STAGE=''
cf_log "Verified and installed libghostty-vt $VERSION."
