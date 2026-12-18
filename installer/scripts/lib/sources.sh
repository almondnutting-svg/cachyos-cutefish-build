#!/usr/bin/env bash

cf_expected_repo_url() { printf 'https://github.com/cutefishos/%s.git' "$1"; }

cf_verify_repo() {
    local repo="$1" path="$2" expected actual head
    [[ -d "$path" && ! -L "$path" && -d "$path/.git" && ! -L "$path/.git" ]] || { cf_error "Missing or invalid Git checkout for $repo: $path"; return 1; }
    [[ "$(stat -c '%u' -- "$path")" == "$(id -u)" ]] || { cf_error "Source checkout is not owned by the calling user: $path"; return 1; }
    head="$(git -C "$path" rev-parse --verify HEAD 2>/dev/null)" || { cf_error "Git checkout has no valid HEAD: $path"; return 1; }
    expected="$(cf_expected_repo_url "$repo")"
    actual="$(git -C "$path" remote get-url origin 2>/dev/null)" || { cf_error "Repository has no origin remote: $path"; return 1; }
    [[ "$actual" == "$expected" ]] || { cf_error "Unexpected origin for $repo. Expected $expected; found $actual. Refusing to build or update."; return 1; }
    [[ "$head" =~ ^[0-9a-fA-F]{40,64}$ ]] || { cf_error "Invalid Git commit ID for $repo: $head"; return 1; }
}

cf_clone_repo() {
    local repo="$1" url="$2" path="$3" parent tmp staged
    parent="$(dirname -- "$path")"
    [[ "$url" == "$(cf_expected_repo_url "$repo")" ]] || cf_die "Refusing unexpected clone URL for $repo: $url"
    mkdir -p -- "$parent"
    if [[ -L "$path" ]]; then cf_die "Refusing to use a symlink as source checkout: $path"; fi
    if [[ -d "$path/.git" ]]; then
        cf_verify_repo "$repo" "$path" || cf_die "Source checkout verification failed for $repo. Back it up and re-clone explicitly."
        cf_log "Verified official source checkout: $repo"
        return 0
    elif [[ -e "$path" ]]; then
        if [[ -d "$path" && -z "$(find "$path" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
            rmdir -- "$path"
        else
            cf_die "Expected an official Git checkout at $path, but this path is occupied. Move it aside; the installer will not delete user data."
        fi
    fi

    # Clean only installer-marked, user-owned temporary clones from a previous
    # interrupted run. Unknown directories are never touched.
    local stale
    for stale in "$parent"/."$(basename "$path")".clone.*; do
        [[ -d "$stale" && ! -L "$stale" && -f "$stale/.cutefish-installer-clone" ]] || continue
        [[ "$(stat -c '%u' -- "$stale")" == "$(id -u)" ]] || continue
        rm -rf -- "$stale"
    done
    tmp="$(mktemp -d "${parent}/.$(basename "$path").clone.XXXXXX")"
    chmod 0700 "$tmp"
    : > "$tmp/.cutefish-installer-clone"
    chmod 0600 "$tmp/.cutefish-installer-clone"
    staged="$tmp/checkout"
    cf_log "Cloning official repository $repo from $url"
    if ! git clone --depth 1 "$url" "$staged"; then
        rm -rf -- "$tmp"
        cf_die "Git clone failed for $repo. No incomplete checkout was left in the target path."
    fi
    cf_verify_repo "$repo" "$staged" || { rm -rf -- "$tmp"; cf_die "Cloned repository failed origin/HEAD verification: $repo"; }
    mv -- "$staged" "$path"
    rm -f -- "$tmp/.cutefish-installer-clone"
    rmdir -- "$tmp"
}

cf_selected_repos() {
    # shellcheck disable=SC1091
    source "$CF_ROOT/config/components.conf"
    CF_SELECTED_REPOS=("${CUTEFISH_REQUIRED_REPOS[@]}" "${CUTEFISH_RECOMMENDED_REPOS[@]}" "$CUTEFISH_DM_REPO")
    if [[ "$CUTEFISH_PROFILE" == full ]]; then CF_SELECTED_REPOS+=("${CUTEFISH_OPTIONAL_REPOS[@]}"); fi
    if [[ "$WITH_COMPUTER_USE" == 1 ]]; then CF_SELECTED_REPOS+=("$CUTEFISH_COMPUTER_USE_REPO"); fi
}

cf_write_source_lock() {
    local tmp repo path commit
    tmp="$(mktemp "${CUTEFISH_STATE_DIR}/.sources.lock.XXXXXX")"
    printf '# repo\tcommit\torigin\n' > "$tmp"
    for repo in cutefish; do
        path="$CUTEFISH_SOURCE_DIR"
        cf_verify_repo "$repo" "$path" || { rm -f "$tmp"; return 1; }
        commit="$(git -C "$path" rev-parse HEAD)"
        printf '%s\t%s\t%s\n' "$repo" "$commit" "$(cf_expected_repo_url "$repo")" >> "$tmp"
    done
    for repo in "${CF_SELECTED_REPOS[@]}"; do
        path="$(cf_repo_path "$repo")"
        cf_verify_repo "$repo" "$path" || { rm -f "$tmp"; return 1; }
        commit="$(git -C "$path" rev-parse HEAD)"
        printf '%s\t%s\t%s\n' "$repo" "$commit" "$(cf_expected_repo_url "$repo")" >> "$tmp"
    done
    chmod 0600 "$tmp"
    mv -f -- "$tmp" "$CUTEFISH_STATE_DIR/sources.lock.tsv"
}

cf_clone_sources() {
    local repo
    cf_require git
    mkdir -p -- "$CUTEFISH_WORKDIR" "$CUTEFISH_SOURCE_DIR"
    cf_clone_repo cutefish "$(cf_expected_repo_url cutefish)" "$CUTEFISH_SOURCE_DIR"
    cf_selected_repos
    for repo in "${CF_SELECTED_REPOS[@]}"; do
        cf_clone_repo "$repo" "$(cf_expected_repo_url "$repo")" "$(cf_repo_path "$repo")"
    done
    cf_write_source_lock
}

cf_reverse_local_patches() {
    local patch repo source
    local patch_dir="$CF_ROOT/patches"
    [[ -d "$patch_dir" ]] || return 0
    while IFS= read -r -d '' patch; do
        repo="$(basename -- "$(dirname -- "$patch")")"
        source="$(cf_repo_path "$repo")"
        [[ -d "$source/.git" ]] || cf_die "Patch refers to a missing checkout: $repo"
        if git -C "$source" apply --reverse --check "$patch" >/dev/null 2>&1; then
            cf_log "Temporarily reversing installer patch before source update: ${repo}/$(basename -- "$patch")"
            git -C "$source" apply --reverse "$patch"
        elif git -C "$source" apply --check "$patch" >/dev/null 2>&1; then
            : # patch is already absent
        else
            cf_die "Cannot safely identify patch state before update: $patch"
        fi
    done < <(find "$patch_dir" -mindepth 2 -type f -name '*.patch' -print0 | sort -z)
}

cf_update_sources() {
    local repo path branch upstream_ref target status
    local -a repos=(cutefish) paths=() targets=()
    [[ -d "$CUTEFISH_SOURCE_DIR/.git" ]] || cf_die "Official Cutefish workspace not found: $CUTEFISH_SOURCE_DIR. Run install.sh first."
    cf_verify_repo cutefish "$CUTEFISH_SOURCE_DIR" || cf_die 'Workspace verification failed.'
    cf_selected_repos
    repos+=("${CF_SELECTED_REPOS[@]}")

    # Patches are reapplied by build.sh after the update. Reversing only known
    # installer patches makes the Git trees clean without touching user edits.
    cf_reverse_local_patches

    cf_log 'Preflighting all selected repositories before advancing any local branch.'
    for repo in "${repos[@]}"; do
        if [[ "$repo" == cutefish ]]; then path="$CUTEFISH_SOURCE_DIR"; else path="$(cf_repo_path "$repo")"; fi
        cf_verify_repo "$repo" "$path" || cf_die "Refusing to update unverified repository: $repo"
        status="$(git -C "$path" status --porcelain --untracked-files=all)"
        [[ -z "$status" ]] || cf_die "Repository $repo has uncommitted user changes after installer patches were reversed. Commit/stash/review them before updating."
        branch="$(git -C "$path" symbolic-ref --quiet --short HEAD 2>/dev/null)" || cf_die "Repository $repo is in detached-HEAD state; refusing an implicit update."
        upstream_ref="$(git -C "$path" rev-parse --symbolic-full-name "${branch}@{upstream}" 2>/dev/null)" || cf_die "Repository $repo has no configured upstream branch."
        [[ "$upstream_ref" == refs/remotes/origin/* ]] || cf_die "Repository $repo tracks a non-origin upstream ($upstream_ref); refusing update."
        if [[ "$(git -C "$path" rev-parse --is-shallow-repository 2>/dev/null || printf false)" == true ]]; then
            git -C "$path" fetch --unshallow --prune origin || cf_die "Could not deepen shallow history for repository $repo; no local branch has been advanced."
        else
            git -C "$path" fetch --prune origin || cf_die "Fetch failed for repository $repo; no local branch has been advanced."
        fi
        target="$(git -C "$path" rev-parse --verify "${upstream_ref}^{commit}" 2>/dev/null)" || cf_die "Cannot resolve fetched upstream for $repo."
        git -C "$path" merge-base --is-ancestor HEAD "$target" || cf_die "Repository $repo is not a fast-forward from its current HEAD; refusing to rewrite local history."
        paths+=("$path")
        targets+=("$target")
    done

    cf_log 'All repositories fetched and verified as fast-forward candidates. Advancing them now.'
    for i in "${!repos[@]}"; do
        path="${paths[i]}"
        target="${targets[i]}"
        if [[ "$(git -C "$path" rev-parse HEAD)" != "$target" ]]; then
            git -C "$path" merge --ff-only "$target" || cf_die "Unexpected fast-forward failure in ${repos[i]}; inspect source.lock and logs before retrying."
        fi
    done
    cf_write_source_lock
}
cf_is_selected_repo() {
    local candidate="$1" selected
    for selected in "${CF_SELECTED_REPOS[@]}"; do
        [[ "$selected" == "$candidate" ]] && return 0
    done
    return 1
}

cf_apply_local_patches() {
    local repo patch dir
    dir="$CF_ROOT/patches"
    [[ -d "$dir" ]] || return 0
    while IFS= read -r -d '' patch; do
        repo="$(basename -- "$(dirname -- "$patch")")"
        cf_is_selected_repo "$repo" || cf_die "Patch refers to a component that is not selected: $repo"
        [[ -d "$(cf_repo_path "$repo")/.git" ]] || cf_die "Patch $patch refers to a missing checkout: $repo"
        if git -C "$(cf_repo_path "$repo")" apply --reverse --check "$patch" >/dev/null 2>&1; then
            cf_log "Patch already applied: ${repo}/$(basename -- "$patch")"
        elif git -C "$(cf_repo_path "$repo")" apply --check "$patch"; then
            cf_log "Applying reviewed compatibility patch: ${repo}/$(basename -- "$patch")"
            git -C "$(cf_repo_path "$repo")" apply "$patch"
        else
            cf_die "Patch does not apply cleanly: $patch. Review upstream changes before continuing."
        fi
    done < <(find "$dir" -mindepth 2 -type f -name '*.patch' -print0 | sort -z)
}
