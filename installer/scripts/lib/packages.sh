#!/usr/bin/env bash

cf_load_package_arrays() {
    mapfile -t CF_BUILD_PACKAGES < <(cf_read_list "$CF_ROOT/config/packages-build.txt")
    mapfile -t CF_RUNTIME_PACKAGES < <(cf_read_list "$CF_ROOT/config/packages-runtime.txt")
    CF_PROFILE_PACKAGES=()
    if [[ "$CUTEFISH_PROFILE" == full ]]; then
        mapfile -t CF_PROFILE_PACKAGES < <(cf_read_list "$CF_ROOT/config/packages-full.txt")
    fi
    if [[ "$WITH_COMPUTER_USE" == 1 ]]; then
        CF_PROFILE_PACKAGES+=(rust)
    fi

    # Lists are intentionally split by purpose; deduplicate packages shared by
    # build/runtime sets before passing the final argument vector to pacman.
    local package
    local -A seen=()
    CF_ALL_PACKAGES=()
    for package in "${CF_BUILD_PACKAGES[@]}" "${CF_RUNTIME_PACKAGES[@]}" "${CF_PROFILE_PACKAGES[@]}"; do
        [[ "$package" =~ ^[A-Za-z0-9@._+-]+$ ]] || cf_die "Invalid package name in installer config: $package"
        [[ -n "${seen[$package]+x}" ]] && continue
        seen[$package]=1
        CF_ALL_PACKAGES+=("$package")
    done
}

# Filter out packages whose capability is already satisfied by a conflicting
# replacement/provider installed on the host (for example, CachyOS ships
# zlib-ng-compat which provides zlib and conflicts with core/zlib).
cf_filter_provided_packages() {
    local pkg
    CF_INSTALL_PACKAGES=()
    for pkg in "$@"; do
        if ! pacman -Qq "$pkg" >/dev/null 2>&1 && pacman -T "$pkg" >/dev/null 2>&1; then
            cf_log "Package requirement '$pkg' is already satisfied by an installed provider (preserving host provider)."
            continue
        fi
        CF_INSTALL_PACKAGES+=("$pkg")
    done
}

cf_install_packages() {
    cf_require_nonroot
    cf_require_sudo
    cf_load_package_arrays
    cf_filter_provided_packages "${CF_ALL_PACKAGES[@]}"
    cf_log 'Refreshing the complete system and installing the selected build/runtime dependencies.'
    cf_log 'A full pacman -Syu is intentional; partial upgrades are unsupported on Arch-based systems.'
    sudo pacman -Syu --needed -- "${CF_INSTALL_PACKAGES[@]}"
}

cf_check_modules() {
    local module
    for module in "$@"; do
        pkg-config --exists "$module" || cf_die "Required pkg-config module '$module' is missing. Find its provider with: pacman -F '${module}.pc'"
    done
}

cf_check_build_toolchain() {
    local cmd cmake_version cmake_major cmake_minor
    if [[ -d /usr/lib/qt6/bin && ":$PATH:" != *":/usr/lib/qt6/bin:"* ]]; then
        export PATH="/usr/lib/qt6/bin:$PATH"
    fi
    for cmd in git cmake ninja pkg-config clang clang++ objdump python3 msgfmt curl minisign realpath wayland-scanner gtk-update-icon-cache tar xz make ldconfig; do
        cf_require "$cmd"
    done
    cmake_version="$(cmake --version | awk 'NR == 1 {print $3}')"
    IFS=. read -r cmake_major cmake_minor _ <<< "$cmake_version"
    [[ "$cmake_major" =~ ^[0-9]+$ && "$cmake_minor" =~ ^[0-9]+$ ]] || cf_die "Could not parse CMake version: $cmake_version"
    (( cmake_major > 3 || (cmake_major == 3 && cmake_minor >= 22) )) || cf_die "CMake >= 3.22 is required; found $cmake_version."

    pkg-config --atleast-version=1.23 wayland-client || cf_die 'wayland-client >= 1.23 is required.'
    pkg-config --atleast-version=1.39 wayland-protocols || cf_die 'wayland-protocols >= 1.39 is required.'
    pkg-config --atleast-version=0.3.65 libpipewire-0.3 || cf_die 'PipeWire >= 0.3.65 is required.'

    # Required + recommended modules from the upstream build guide and CMakeLists.
    cf_check_modules wayland-server wayland-egl egl glesv2 gbm libdrm libinput libseat libudev \
        libsystemd xkbcommon fontconfig freetype2 harfbuzz harfbuzz-subset \
        icu-uc icu-i18n expat libpng libjpeg zlib libwebp libwebpdemux libtiff-4 libheif \
        libjxl libjxl_threads lcms2 libopenjp2 libhwy absl_base absl_flat_hash_set \
        absl_inlined_vector absl_cleanup libspa-0.2 libavcodec libavformat \
        libavutil libswscale libva xcb xcb-composite xcb-xfixes xcb-shape \
        xcb-sync libarchive fuse3 libmtp smbclient libssh libzip liblzma libcrypt \
        xcursor libpcre2-8
    pkg-config --atleast-version=7.85 libcurl || cf_die 'libcurl >= 7.85 is required (for filemanager and calendar).'

    [[ -f /usr/include/security/pam_appl.h ]] || cf_die 'PAM development header missing: install Arch package pam.'
    ldconfig -p 2>/dev/null | grep -Eq 'libpam[.]so' || cf_die 'PAM shared library is missing.'
    [[ -f /usr/include/zip.h ]] || cf_die 'libzip development header missing: install Arch package libzip.'
    [[ -f /usr/include/bzlib.h ]] || cf_die 'bzip2 development header missing: install Arch package bzip2.'

    printf '#if __cplusplus < 202002L\n#error C++20 is required\n#endif\nint main() { return 0; }\n' | \
        clang++ -std=c++20 -x c++ -fsyntax-only - || cf_die 'The installed Clang compiler cannot compile C++20 code.'

    if [[ "$CUTEFISH_PROFILE" == full ]]; then
        cf_require qtpaths6
        cf_check_modules librsvg-2.0 libcurl libical Qt6Core Qt6Gui Qt6Widgets Qt6DBus Qt6Quick Qt6Svg
        pkg-config --atleast-version=2.0 mpv || cf_die 'libmpv >= 2.0 pkg-config module is required for video-player.'
    fi
    if [[ "$WITH_COMPUTER_USE" == 1 ]]; then
        cf_require cargo
        cf_require rustc
    fi
    cf_log "CMake $cmake_version and all selected upstream build modules are available."
}
