#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/packages.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/sources.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/safety.sh"

CLEAN_STATE=0
CF_TRUST_LEGACY_MANIFESTS="${CF_TRUST_LEGACY_MANIFESTS:-0}"
while (($#)); do
    case "$1" in
        --clean-state) CLEAN_STATE=1; shift ;;
        --profile)
            (($# >= 2)) || cf_die '--profile requires core or full.'
            CUTEFISH_PROFILE="$2"; shift 2 ;;
        --core) CUTEFISH_PROFILE=core; shift ;;
        --full) CUTEFISH_PROFILE=full; shift ;;
        --jobs)
            (($# >= 2)) || cf_die '--jobs requires a positive integer.'
            JOBS="$2"; shift 2 ;;
        --with-computer-use) WITH_COMPUTER_USE=1; shift ;;
        --no-computer-use) WITH_COMPUTER_USE=0; shift ;;
        --trust-legacy-manifests) CF_TRUST_LEGACY_MANIFESTS=1; export CF_TRUST_LEGACY_MANIFESTS; shift ;;
        --help|-h)
            printf 'Usage: ./scripts/build.sh [--profile core|full] [--jobs N] [--with-computer-use|--no-computer-use] [--trust-legacy-manifests] [--clean-state]\n'
            exit 0 ;;
        *) cf_die "Unknown build option: $1" ;;
    esac
done

cf_require_nonroot
cf_validate_config
cf_prepare_workspace
cf_acquire_lock
cf_init_log build
cf_trap_errors
cf_check_arch_linux
cf_supported_arch
cf_require_sudo
cf_save_config
cf_require cmake
cf_require ninja
cf_require pkg-config
cf_require git
cf_require realpath

# Keep large compiler/linker temporary files off small /tmp tmpfs on 4 GB hosts.
export TMPDIR="$CUTEFISH_TMP_DIR"
export CMAKE_BUILD_PARALLEL_LEVEL="$JOBS"
export MAKEFLAGS="-j${JOBS}"
export PKG_CONFIG_PATH="/usr/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
if [[ -d /usr/lib/qt6/bin && ":$PATH:" != *":/usr/lib/qt6/bin:"* ]]; then
    export PATH="/usr/lib/qt6/bin:$PATH"
fi

cf_prepare_ninja_wrapper
cf_check_build_toolchain

[[ -d "$CUTEFISH_SOURCE_DIR/.git" ]] || cf_die "Official sources not found at $CUTEFISH_SOURCE_DIR. Run ./install.sh first."
cf_selected_repos
cf_verify_repo cutefish "$CUTEFISH_SOURCE_DIR" || cf_die 'Workspace source verification failed.'
for selected_repo in "${CF_SELECTED_REPOS[@]}"; do
    cf_verify_repo "$selected_repo" "$(cf_repo_path "$selected_repo")" || cf_die "Source verification failed for $selected_repo."
done

# shellcheck disable=SC1091
source "$CF_ROOT/config/components.conf"
mkdir -p -- "$CUTEFISH_STATE_DIR" "$CUTEFISH_BUILD_DIR"
# Remove only stale temporary Cargo source exports left by an interrupted
# optional Computer Use build. They live exclusively inside our private workdir.
for stale_computer_build in "$CUTEFISH_WORKDIR"/computer-use-build.*; do
    [[ -d "$stale_computer_build" && ! -L "$stale_computer_build" ]] || continue
    [[ "$(stat -c '%u' -- "$stale_computer_build" 2>/dev/null || true)" == "$(id -u)" ]] || continue
    [[ -f "$stale_computer_build/.cutefish-computer-use-build" && ! -L "$stale_computer_build/.cutefish-computer-use-build" ]] || continue
    rm -rf -- "$stale_computer_build"
done
if (( CLEAN_STATE )); then
    cf_warn 'Clearing build fingerprints. Installed files remain; selected components will be rebuilt/reinstalled.'
    rm -f -- "$CUTEFISH_STATE_DIR"/*.fingerprint
fi

cf_apply_local_patches
PATCH_FINGERPRINT="$(find "$CF_ROOT/patches" -mindepth 2 -type f -name '*.patch' -print0 2>/dev/null | sort -z | xargs -0r sha256sum | sha256sum | awk '{print $1}')"

# The official toolkit/framework scripts fetch the exact Skia/PDFium revisions
# recorded in their source trees. Run them as the unprivileged build user.
for fetch_spec in \
    "cutefish-toolkit|scripts/fetch-skia.sh|skia" \
    "cutefish-framework|scripts/fetch-pdfium.sh|pdfium"; do
    IFS='|' read -r repo relative marker <<< "$fetch_spec"
    helper="$(cf_repo_path "$repo")/$relative"
    [[ -f "$helper" ]] || cf_die "Required upstream fetch helper is missing: $helper"
    commit="$(git -C "$(cf_repo_path "$repo")" rev-parse HEAD)"
    fingerprint="${commit}|patches=${PATCH_FINGERPRINT}"
    marker_file="$CUTEFISH_STATE_DIR/${marker}.fingerprint"
    if [[ ! -f "$marker_file" || "$(<"$marker_file")" != "$fingerprint" ]]; then
        cf_log "Fetching upstream-pinned $marker dependencies for $repo."
        (cd "$(cf_repo_path "$repo")" && bash "$helper")
        printf '%s\n' "$fingerprint" > "$marker_file"
        chmod 0600 "$marker_file"
    else
        cf_log "$marker dependencies already match upstream commit $commit."
    fi
done

# Build only the repositories selected by the chosen profile, preserving the
# official order in components.conf.
REPOS=()
for repo in "${CUTEFISH_BUILD_ORDER[@]}"; do
    if cf_is_selected_repo "$repo"; then REPOS+=("$repo"); fi
done
(( ${#REPOS[@]} > 0 )) || cf_die 'No components selected for build.'

need_terminal=0
need_filemanager=0
for repo in "${REPOS[@]}"; do
    [[ "$repo" == terminal ]] && need_terminal=1
    [[ "$repo" == filemanager ]] && need_filemanager=1
done
if (( need_filemanager )); then
    "$SCRIPT_DIR/fetch-lzfse.sh"
fi
if (( need_terminal )); then
    "$SCRIPT_DIR/fetch-ghostty-vt.sh"
fi

# Some components (notably icons) install via CMake install(SCRIPT ...), which
# does not populate install_manifest.txt. Derive a deterministic manifest from
# the private clean stage directory in that case.
cf_finalize_stage_manifest() {
    local repo="$1" stage="$2" manifest_out="$3"
    if [[ "$repo" == icons ]]; then
        # Icon caches are regenerated on the host after installation rather than
        # tracked as immutable content-fingerprinted files.
        rm -f -- "$stage/usr/share/icons/Cutefish/icon-theme.cache"
    fi
    if [[ -s "$manifest_out" ]]; then
        return 0
    fi
    cf_log "Synthesizing install manifest from clean staging tree for $repo."
    : > "$manifest_out"
    while IFS= read -r -d '' item; do
        printf '%s\n' "${item#"$stage"}" >> "$manifest_out"
    done < <(find "$stage" \( -type f -o -type l \) -print0 | sort -z)
}

for repo in "${REPOS[@]}"; do
    src="$(cf_repo_path "$repo")"
    build="$(cf_build_path "$repo")"
    manifest="$(cf_manifest_path "$repo")"
    current_manifest="$(cf_current_manifest_path "$repo")"
    legacy_manifest="$(cf_legacy_manifest_path "$repo")"
    [[ -f "$src/CMakeLists.txt" ]] || cf_die "No CMakeLists.txt found for component $repo ($src)."
    commit="$(git -C "$src" rev-parse HEAD)"
    cmake_version="$(cmake --version | awk 'NR == 1 {print $3}')"
    compiler_version="$(clang++ --version | awk 'NR == 1 {print $0}')"
    fingerprint="installer=0.2.0|${commit}|${BUILD_TYPE}|clang=${compiler_version}|cmake=${cmake_version}|arch=$(uname -m)|prefix=/usr|BUILD_TESTING=OFF|profile=${CUTEFISH_PROFILE}|patches=${PATCH_FINGERPRINT}"

    if cf_fingerprint_matches "$repo" "$fingerprint" && cf_manifest_all_present "$current_manifest"; then
        cf_log "Resume: $repo is already installed at the recorded source/build configuration."
        continue
    fi

    [[ ! -L "$build" ]] || cf_die "Build directory must not be a symlink: $build"
    if [[ -e "$build" ]]; then
        [[ -d "$build" && "$(stat -c '%u' "$build")" == "$(id -u)" ]] || cf_die "Unsafe or non-user-owned build directory: $build"
    fi
    mkdir -p -- "$build"
    stage="$build/stage"
    cmake_build="$build/cmake"
    if [[ -L "$cmake_build" ]]; then
        cf_die "CMake build directory must not be a symlink: $cmake_build"
    elif [[ -e "$cmake_build" ]]; then
        [[ -d "$cmake_build" && "$(stat -c '%u' -- "$cmake_build")" == "$(id -u)" ]] || cf_die "Unsafe or non-user-owned CMake build directory: $cmake_build"
    fi
    if [[ -L "$stage" ]]; then rm -f -- "$stage"; elif [[ -e "$stage" ]]; then rm -rf -- "$stage"; fi
    mkdir -p -- "$stage"

    cf_log "===== CONFIGURE: $repo @ ${commit:0:12} ====="
    cmake -S "$src" -B "$cmake_build" -G Ninja \
        -DCMAKE_INSTALL_PREFIX=/usr \
        -DCMAKE_BUILD_TYPE="$BUILD_TYPE" \
        -DCMAKE_MAKE_PROGRAM="$(command -v ninja)" \
        -DCMAKE_C_COMPILER=clang \
        -DCMAKE_CXX_COMPILER=clang++ \
        -DBUILD_TESTING=OFF

    cf_log "===== BUILD: $repo with ${JOBS} parallel job(s) ====="
    cmake --build "$cmake_build" --parallel "$JOBS"

    cf_log "===== STAGE INSTALL: $repo (without root) ====="
    DESTDIR="$stage" cmake --install "$cmake_build"
    cf_finalize_stage_manifest "$repo" "$stage" "$cmake_build/install_manifest.txt"
    [[ -s "$cmake_build/install_manifest.txt" ]] || cf_die "CMake produced no install manifest for $repo."
    cf_install_staged_manifest "$stage" "$cmake_build/install_manifest.txt" || cf_die "Validated staging/install failed for $repo."

    if [[ "$repo" == icons ]] && [[ -d /usr/share/icons/Cutefish ]] && cf_have gtk-update-icon-cache; then
        sudo gtk-update-icon-cache -f -t /usr/share/icons/Cutefish || cf_warn 'Could not update /usr/share/icons/Cutefish icon cache.'
    fi

    install -m 0600 -- "$cmake_build/install_manifest.txt" "$current_manifest"
    cf_merge_owned_manifest "$legacy_manifest" "$manifest" "$manifest" || cf_die "Could not migrate legacy uninstall manifest for $repo."
    cf_merge_owned_manifest "$manifest" "$current_manifest" "$manifest" || cf_die "Could not update cumulative uninstall manifest for $repo."
    cf_write_fingerprint "$repo" "$fingerprint"
    cf_log "Installed and recorded $repo. Removing bulky temporary object/stage files to conserve disk space."
    rm -rf -- "$build"
done

if [[ "$WITH_COMPUTER_USE" == 1 ]]; then
    repo="$CUTEFISH_COMPUTER_USE_REPO"
    src="$(cf_repo_path "$repo")"
    [[ -f "$src/Cargo.toml" ]] || cf_die 'Computer Use Cargo.toml is missing.'
    cf_require cargo
    commit="$(git -C "$src" rev-parse HEAD)"
    fingerprint="installer=0.2.0|${commit}|cargo-release|profile=full"
    manifest="$(cf_manifest_path "$repo")"
    current_manifest="$(cf_current_manifest_path "$repo")"
    legacy_manifest="$(cf_legacy_manifest_path "$repo")"
    if cf_fingerprint_matches "$repo" "$fingerprint" && cf_manifest_all_present "$current_manifest"; then
        cf_log 'Computer Use server already installed at the recorded revision.'
    else
        # Export a clean tracked source snapshot. The Debian-only .cargo
        # config is deliberately excluded without modifying the user's clone.
        tmp_source="$(mktemp -d "${CUTEFISH_WORKDIR}/computer-use-build.XXXXXX")"
        printf 'installer=0.2.0\n' > "$tmp_source/.cutefish-computer-use-build"
        chmod 0600 "$tmp_source/.cutefish-computer-use-build"
        if ! git -C "$src" archive --format=tar HEAD | tar -x -C "$tmp_source"; then
            rm -rf -- "$tmp_source"
            cf_die 'Could not export the Computer Use source tree.'
        fi
        # Preserve tracked local changes using Git's default path restrictions;
        # never use --unsafe-paths when applying patches to the build export.
        if ! git -C "$src" diff --binary HEAD | (cd "$tmp_source" && git apply -); then
            rm -rf -- "$tmp_source"
            cf_die 'Could not apply the local Computer Use working-tree changes to its isolated build export.'
        fi
        # The Debian-only Cargo configuration is removed after applying local
        # changes so a modified config cannot accidentally reintroduce it.
        rm -f -- "$tmp_source/.cargo/config" "$tmp_source/.cargo/config.toml"
        cf_log "Building optional Computer Use MCP server (${JOBS} job(s)) from an isolated source export."
        cargo_status=0
        if [[ -f "$tmp_source/Cargo.lock" ]]; then
            (cd "$tmp_source" && cargo build --release --locked --jobs "$JOBS") || cargo_status=$?
        else
            cf_warn 'Upstream Computer Use checkout has no Cargo.lock; Cargo will resolve dependency versions online.'
            (cd "$tmp_source" && cargo build --release --jobs "$JOBS") || cargo_status=$?
        fi
        binary="$tmp_source/target/release/cutefish-computer-use"
        if (( cargo_status != 0 )) || [[ ! -x "$binary" ]]; then
            rm -rf -- "$tmp_source"
            cf_die "Cargo build failed (exit $cargo_status) or did not create cutefish-computer-use. The official source checkout was left untouched."
        fi
        destination=/usr/bin/cutefish-computer-use
        staged="$tmp_source/stage"
        mkdir -p -- "$staged/usr/bin"
        install -m 0755 -- "$binary" "$staged/usr/bin/cutefish-computer-use"
        printf '%s\n' "$destination" > "$tmp_source/install_manifest.txt"
        cf_install_staged_manifest "$staged" "$tmp_source/install_manifest.txt" || {
            rm -rf -- "$tmp_source"
            cf_die 'Validated Computer Use installation transaction failed.'
        }
        install -m 0600 -- "$tmp_source/install_manifest.txt" "$current_manifest"
        cf_merge_owned_manifest "$legacy_manifest" "$manifest" "$manifest" || {
            rm -rf -- "$tmp_source"
            cf_die 'Could not migrate legacy Computer Use ownership manifest.'
        }
        cf_merge_owned_manifest "$manifest" "$current_manifest" "$manifest" || {
            rm -rf -- "$tmp_source"
            cf_die 'Could not update cumulative Computer Use uninstall manifest.'
        }
        cf_write_fingerprint "$repo" "$fingerprint"
        rm -rf -- "$tmp_source"
    fi
fi

sudo ldconfig 2>/dev/null || true
cf_log 'All selected Cutefish components have been built and installed.'
