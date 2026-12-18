# Changelog

## 0.1.4 — 2026-12-18

### Security, ownership and concurrency
- Added a global per-user installer lock in addition to the workspace lock, preventing simultaneous system changes even when separate work directories are configured; nested scripts must prove both inherited descriptors.
- Excluded live CMake build manifests from historical ownership detection and uninstall. Only durable installer state manifests can be used for legacy migration, preventing the current build from authorizing replacement/removal of unowned files.
- Refuse to overwrite existing unowned system files. Installed files are tracked with content/symlink fingerprints; user-modified files and pacman-owned paths are preserved.
- Fixed the uninstaller's path-traversal vulnerability, restricted tracked-file removal to validated paths, and made `/etc` removal opt-in.
- Never execute upstream CMake install scripts as root. Build and stage as the normal user, validate staged paths/symlinks/types and install approved files through atomic, journaled operations.

### Transactions, recovery and migration
- Moved new file-install journals and backups out of the user-writable workspace into `/var/lib/cutefish-cachyos-installer/transactions`, guarded by root ownership and mode 0700; recovery still recognizes the legacy 0.1.0–0.1.2 workspace location.
- Recovery preserves non-empty transaction directories without a valid journal and treats ambiguous legacy path-only journal entries conservatively instead of guessing whether a destination was partially installed or edited by the user.
- Split exact-current component manifests from cumulative uninstall manifests so upgrades retain tracking of files from earlier component revisions.
- Added strict ownership-ledger snapshot markers and validation during interrupted-transaction recovery.
- Made legacy ownership migration opt-in and incremental; files already fingerprint-tracked cannot be downgraded to the weaker legacy policy.

### Source, build and component correctness
- Verify official Git origin, branch/upstream and commit identity before build/update; update only by fast-forward and preflight all selected repositories before advancing any local branch.
- Corrected Arch package/module mapping, including package `pcre2` / module `libpcre2-8` and package `libxcursor` / module `xcursor`.
- Corrected the Cutefish component dependency/build order and added selected-component `pkg-config`, C++20 and runtime/build dependency preflight checks.
- Preserve Text Editor and System Monitor as distinct applications; keep the full application profile separate from the core desktop set.
- Persist profile, job count, Computer Use selection and build type so resume/update use the same configuration.
- Cap Ninja parallelism, including upstream Skia/PDFium helper invocations, and use one job by default below 8 GiB effective memory.
- Build optional Computer Use only by explicit opt-in from an isolated source export; remove Debian-specific Cargo configuration only in that export and use `--locked` when a lockfile is present.

### Display manager and bootstrap safety
- Keep Cutefish DM activation separate from building. Missing or stale rollback snapshots never trigger a guessed display-manager/default-target change; emergency `multi-user.target` fallback requires an explicit option.
- Validate the Cutefish greeter account/home, GPU KMS/GBM/EGL/OpenGL ES readiness and systemd state before switching; preserve the prior display-manager alias, enable/mask state, active state and default target.
- Refuse rollback/reconfiguration after the user has changed the display-manager alias or default boot target; successful rollback consumes its one-time snapshot.
- Verify Zig and libghostty-vt archives with upstream minisign keys and validate archive member/link paths. Preserve unrecognized caches and pre-existing bootstrap directories instead of deleting or chmodding them.
- Bump source-build fingerprints and terminal bootstrap cache namespace to 0.1.4.

## 0.1.2 — 2026-12-18

### Correctness and recovery
- Corrected the Arch package name `pcre2` and pkg-config module `xcursor`.
- Made no-snapshot rollback conditional on verified Cutefish DM selection/enabled/active state; ordinary rollback calls no longer alter an unrelated desktop's default target.
- Recovery removes no-journal transaction directories only when they are empty; unknown non-empty data is preserved.
- Split exact-current component manifests from cumulative uninstall manifests so upgrades retain tracking of files from earlier component revisions.
- Bumped component fingerprints to force one rebuild under the corrected installer logic.

## 0.1.1 — 2026-12-18

### Security and installation
- Fixed uninstaller path traversal and restricted tracked-file removal to validated `/usr`/opt-in `/etc` paths.
- Replaced privileged upstream `cmake --install` execution with unprivileged `DESTDIR` staging, full path/symlink/special-file validation, package-owner collision checks, atomic file replacement, and per-component backups.
- Added transaction journal and `recover.sh` for power-loss/interruption recovery.
- Sanitized installed modes to ordinary 0644/0755; setuid/setgid and world-writable bits are not propagated.
- Preserved the existing display manager by default; `--enable-dm` is explicit.
- Added automatic display-manager rollback and improved previous enabled/masked-state snapshot/restore.
- Hardened greeter-home checks, source checkout ownership/origin verification, and workspace state directories.

### Build correctness and reliability
- Corrected repository build order to match the current upstream build guide.
- Added full selected-profile pkg-config module checks.
- Added persistent profile/jobs/Computer Use/build-type state.
- Capped Ninja parallelism for upstream Skia/PDFium helper scripts as well as CMake builds.
- Builds Computer Use from an isolated source export; Debian-only Cargo configuration is removed only from the temporary copy.
- Added signed archive path checks for Zig/libghostty-vt and installed the terminal library via the same validated staging path.
- Added GBM EGL/OpenGL ES runtime readiness checks before display-manager activation.

## 0.1.0 — 2026-12-18

- Initial source-based installer for current upstream Cutefish Wayland.
