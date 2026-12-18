#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/sources.sh"

CF_TRUST_LEGACY_MANIFESTS=0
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
        --trust-legacy-manifests) CF_TRUST_LEGACY_MANIFESTS=1; export CF_TRUST_LEGACY_MANIFESTS; shift ;;
        --help|-h)
            printf 'Usage: ./scripts/update.sh [--profile core|full] [--jobs N] [--with-computer-use|--no-computer-use] [--trust-legacy-manifests]\n'
            exit 0 ;;
        *) cf_die "Unknown update option: $1" ;;
    esac
done

cf_require_nonroot
cf_validate_config
cf_prepare_workspace
cf_acquire_lock
cf_init_log update
cf_trap_errors
cf_check_arch_linux
cf_require_sudo
cf_save_config
cf_log "Ensuring all selected official repositories exist and have the expected origin (profile=${CUTEFISH_PROFILE}, jobs=${JOBS}, computer_use=${WITH_COMPUTER_USE})."
cf_clone_sources
cf_update_sources
cf_log 'Rebuilding components whose source/configuration fingerprints changed.'
build_args=(--profile "$CUTEFISH_PROFILE" --jobs "$JOBS")
if (( WITH_COMPUTER_USE )); then build_args+=(--with-computer-use); else build_args+=(--no-computer-use); fi
if (( CF_TRUST_LEGACY_MANIFESTS )); then build_args+=(--trust-legacy-manifests); fi
"$SCRIPT_DIR/build.sh" "${build_args[@]}"
"$SCRIPT_DIR/../doctor.sh"
cf_log 'Update workflow completed. Review the diagnostics before rebooting.'
