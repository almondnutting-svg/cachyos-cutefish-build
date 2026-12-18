# Architecture and privilege boundary

## Target and upstream model

The installer targets the current upstream Cutefish Wayland desktop on x86_64 CachyOS/Arch Linux. All upstream components install into `/usr`; custom prefixes are not supported by the session/compositor paths. Cutefish owns its compositor and graphical session; it is not launched inside Niri, Hyprland, KWin, Mutter or X11.

## Workflow

1. A single `pacman -Syu --needed` pass installs selected build/runtime dependencies (filtering virtual providers such as `zlib-ng-compat` satisfying `zlib`). Partial upgrades are intentionally avoided on Arch-based systems.
2. The main `cutefishos/cutefish` workspace and each selected repository are cloned through a temporary path. The repository origin and Git HEAD are verified before build/update, and reviewed local patches (e.g., Arch PAM for `cutefish-dm`) are applied.
3. Upstream-pinned Skia and PDFium helper scripts run as the unprivileged user. A generated Ninja wrapper plus `CMAKE_BUILD_PARALLEL_LEVEL` and `MAKEFLAGS` cap all builds to `JOBS`, and `TMPDIR` is redirected to `$CUTEFISH_WORKDIR/tmp` off small `/tmp` tmpfs.
4. `lzfse-1.0` (`scripts/fetch-lzfse.sh`, if not already installed) and terminal's signed Zig/libghostty-vt (`scripts/fetch-ghostty-vt.sh`) are verified, built unprivileged with `-j${JOBS}`, and installed via the shared validated staging path.
5. CMake components are configured, compiled and installed in the exact order in `config/components.conf`, matching the current upstream build guide (synthesizing manifests for `install(SCRIPT ...)` components such as `icons`). Each component records its source/configuration fingerprint and install manifest.
6. Optional Computer Use is exported from the selected Git revision into a temporary directory; Debian-only Cargo config is removed from that copy only. Cargo builds as the normal user.
7. If `--enable-dm` was supplied, GPU/session readiness is checked, the unprivileged greeter account is validated, and a root-only rollback snapshot is recorded before any systemd transition.

## Staged install transaction

CMake configure/build/install scripts run as the normal user. `cmake --install` runs with `DESTDIR` pointing into the private workspace. Before any system file is changed, the installer validates:

- every manifest path is absolute and within `/usr` or `/etc`;
- no dot/dot-dot, control character, duplicate path, or parent-symlink escape is present;
- every manifest entry exists in the stage;
- the stage contains only `usr` and/or `etc`, ordinary files/directories/symlinks, and symlinks that remain inside staged `/usr` or `/etc`;
- no destination file is owned by pacman and no regular directory is replaced by a file.

Each destination is backed up (if it already existed), journaled, written to a root-created temporary directory on the same filesystem, and atomically renamed into place. A failed component install restores touched paths. An interrupted process leaves a root-owned journal and backups under `/var/lib/cutefish-cachyos-installer/transactions/.install-transaction.*`, outside the user-writable build workspace. `./recover.sh` validates the root-owned journal, backup metadata, destination paths and fingerprints before replaying in reverse. It also recognizes the old workspace location from installer 0.1.0–0.1.2 during migration.

Installed regular files are normalized to 0644 or 0755; source setuid/setgid and world-writable bits are not copied. Symlinks are copied as links after target validation. A cumulative content-fingerprint ownership ledger records regular-file hashes and symlink-target hashes. Updates can replace only unchanged files that the installer previously recorded; files edited after installation are preserved. Legacy path-only manifests require an explicit migration opt-in.

## Resume semantics

A component is skipped only when its source commit, local patch-set hash, build type, compiler, CMake version, profile/options and install manifest match. A missing or unsafe manifest entry forces rebuild. `--clean-state` removes fingerprints but keeps installed files; it intentionally causes selected components to be rebuilt/reinstalled.

## Privilege boundary

Source checkout, Skia/PDFium fetch helpers, Cargo, CMake configuration, compilation and CMake staging run as the calling user. A global per-user advisory lock plus a workspace lock serialize install, build, update, configure, rollback, uninstall and recovery entry points; child processes validate both inherited lock descriptors. `sudo` is limited to pacman, validated destination-file operations, the greeter account, root-only snapshot/journal operations, systemd changes and `ldconfig`. No upstream `cmake --install` process runs as root.

## Display-manager transition

By default the existing manager and default target remain unchanged. `--enable-dm` runs after strict readiness checks. The previous alias target, enable/mask state, active state and default target are stored in `/var/lib/cutefish-cachyos-installer/display-manager.before-cutefish` with root-only permissions. The old DM is disabled only after the snapshot exists; Cutefish DM is enabled for the next boot, not started in the build TTY. A failed transition attempts automatic rollback; `./rollback.sh` remains available from a TTY.

All installer operations additionally acquire a global per-user lock at `~/.cutefish-cachyos-installer.global.lock`, because distinct workspaces still write to the same `/usr` and systemd state. The workspace lock remains in place for workspace integrity. Nested scripts must inherit and validate both open file descriptors.
