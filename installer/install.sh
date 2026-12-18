#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/lib/packages.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/scripts/lib/sources.sh"

ENABLE_DM=0
CF_TRUST_LEGACY_MANIFESTS=0
usage() {
    cat <<'USAGE'
Cutefish CachyOS Installer 0.2.0

Usage:
  ./install.sh [options]

Options:
  --profile core|full    Select component set (default: full)
  --core                 Alias for --profile core
  --full                 Alias for --profile full
  --jobs N               Compile parallelism; auto-detected with a RAM-aware cap
  --with-computer-use    Build optional MCP server (full profile only)
  --no-computer-use      Keep optional MCP server disabled (default)
  --enable-dm            Replace the current display manager after validation
  --no-switch            Build only; leave the current display manager unchanged
  --trust-legacy-manifests  Explicitly trust old path-only installer manifests
  --help                 Show this help

Examples:
  ./install.sh --profile full --jobs 1 --no-switch
  ./doctor.sh --dm-ready && ./scripts/configure.sh  # after the build, only if checks pass
  ./install.sh --profile core --jobs 1
  ./install.sh --profile full --jobs 1 --trust-legacy-manifests

The installer runs as your normal user. It performs a full pacman -Syu,
clones verified official Cutefish repositories, builds them in dependency
order, stages CMake installs without root, validates every path, and copies
only validated files into /usr with sudo.

Cutefish DM is NOT enabled unless --enable-dm is explicitly supplied. A
rollback snapshot is saved before any display-manager state is changed.
Legacy path-only manifests are not trusted by default. Use
--trust-legacy-manifests only when migrating an installation made by 0.1.0-0.1.4.
USAGE
}

while (($#)); do
    case "$1" in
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
        --enable-dm) ENABLE_DM=1; shift ;;
        --no-switch) ENABLE_DM=0; shift ;;
        --trust-legacy-manifests) CF_TRUST_LEGACY_MANIFESTS=1; export CF_TRUST_LEGACY_MANIFESTS; shift ;;
        --help|-h) usage; exit 0 ;;
        *) cf_die "Unknown option: $1" ;;
    esac
done

cf_require_nonroot
cf_validate_config
cf_prepare_workspace
cf_acquire_lock
cf_init_log install
cf_trap_errors
cf_check_arch_linux
cf_supported_arch
cf_require_sudo
cf_save_config
cf_print_env

if (( CF_TRUST_LEGACY_MANIFESTS )); then
    cf_warn 'Legacy path-only manifests are explicitly trusted for this migration. Pacman-owned paths remain protected, but modified legacy files cannot be content-verified.'
fi
cf_log 'Step 1/6: running host, disk and memory preflight checks.'
"$SCRIPT_DIR/doctor.sh" --preflight

cf_log 'Step 2/6: refreshing system packages and installing build/runtime dependencies.'
cf_install_packages
cf_log 'Running the static and isolated safety regression suite before cloning/building any upstream code.'
bash "$SCRIPT_DIR/tests/test-static.sh"
cf_check_build_toolchain

cf_log 'Step 3/6: cloning and verifying official Cutefish repositories.'
cf_clone_sources

cf_log 'Step 4/6: building and installing selected components through validated staging.'
"$SCRIPT_DIR/scripts/build.sh"

cf_log 'Step 5/6: checking the built desktop before any display-manager transition.'
if (( ENABLE_DM )); then
    "$SCRIPT_DIR/doctor.sh" --dm-ready
    cf_log 'Step 6/6: saving the previous display-manager state and enabling Cutefish DM.'
    "$SCRIPT_DIR/scripts/configure.sh"
else
    cf_log 'Step 6/6: display-manager switch skipped; current display manager is untouched.'
fi

if "$SCRIPT_DIR/doctor.sh"; then
    cf_log 'Post-install diagnostics completed without blocking errors.'
else
    cf_error 'Post-install diagnostics found blocking problems; the installation is not declared successful.'
    if (( ENABLE_DM )); then
        cf_warn 'Restoring the previous display-manager configuration before exiting.'
        "$SCRIPT_DIR/rollback.sh" --no-start || cf_warn 'Automatic display-manager rollback failed; run ./rollback.sh from the TTY.'
    fi
    exit 1
fi

printf '\nInstallation workflow finished.\n'
printf 'Profile: %s | Jobs: %s | Computer Use: %s\n' "$CUTEFISH_PROFILE" "$JOBS" "$WITH_COMPUTER_USE"
if (( ENABLE_DM )); then
    printf 'Cutefish DM is enabled for the next boot. To recover from a TTY: ./rollback.sh\n'
    printf 'Reboot when ready: sudo systemctl reboot\n'
else
    printf 'The current display manager was not changed. To enable Cutefish DM after testing: ./scripts/configure.sh\n'
fi
printf 'Logs: %s\n' "$CUTEFISH_LOG_DIR"
