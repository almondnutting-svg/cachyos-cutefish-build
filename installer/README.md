# Cutefish CachyOS Installer

**Revision 0.1.4 — source-based installer for current upstream Cutefish Wayland on x86_64 CachyOS/Arch Linux.**

This project builds official Cutefish repositories from source and installs the selected components into `/usr`. It is designed to be launched by a normal user from a TTY; `sudo` is requested only for pacman and narrowly scoped system operations.

> **Read before running:** Cutefish is its own Wayland compositor, not a desktop session inside Niri, Hyprland, KWin, Mutter or X11. It needs kernel modesetting plus a working EGL/OpenGL ES 2 driver. The full source build is heavy. The installer does not promise that every rolling CachyOS snapshot or every GPU will work.

## What 0.1.4 changes

See [AUDIT-REPORT.md](AUDIT-REPORT.md) for the review scope, regression coverage and remaining unverified items.
For in-place upgrades from earlier installer releases, read [MIGRATION-0.1.4.md](MIGRATION-0.1.4.md).

- Corrected Arch package mapping: package `pcre2` provides pkg-config module `libpcre2-8`; `libxcursor` provides module `xcursor`.
- No-snapshot rollback is a no-op unless Cutefish DM is actually selected/enabled/active.
- Recovery never recursively deletes a non-empty transaction directory that lacks a valid journal.
- Existing unowned system files are never overwritten; only manifest-tracked files from a prior installer run may be replaced.
- Workspace preparation no longer chmods pre-existing folders and refuses ambiguous or unsafe workspace paths.
- New install transaction journals and backups are kept in root-owned mode-0700 directories.
- A missing display-manager snapshot never changes the default boot target unless `--emergency-multi-user` is explicitly requested.
- Split current build manifests from cumulative ownership manifests so upgrades do not lose uninstall tracking for older installed paths.
- Serializes all installer operations for the current user even when different workspaces are configured, and validates inherited lock descriptors in child scripts.
- Prevents live CMake build manifests from being mistaken for previously installed files; legacy ownership is read only from durable installer state.
- Refuses display-manager reconfiguration/rollback after the user has changed the DM alias or default boot target since the original snapshot; successful rollback consumes that snapshot so it cannot undo a later user choice.

- Fixes the uninstaller's path-traversal vulnerability and refuses paths outside `/usr`; `/etc` is preserved unless explicitly purged.
- Never executes upstream CMake install scripts as root. CMake installs into a private `DESTDIR`; the installer validates all staged paths and symlinks, rejects special files and package-owned collisions, and installs through an atomic per-file transaction.
- Keeps a root-owned transaction journal and backup so `./recover.sh` can undo an interrupted staged install.
- Corrects the component build order to match the current official Cutefish build guide.
- Adds comprehensive `pkg-config` checks for the selected components before the long build begins.
- Caps Ninja jobs—including upstream Skia/PDFium helper builds—to the selected `--jobs` value. Automatic parallelism is one job below 8 GiB effective memory and capped at four otherwise.
- Saves profile, jobs, Computer Use selection and build type so update/resume commands retain the original configuration.
- Verifies every source checkout's exact `https://github.com/cutefishos/<repo>.git` origin and valid Git HEAD before building or updating.
- Builds the optional Computer Use server from an isolated source export, removes only the Debian-specific Cargo config from that export, and uses `--locked` when a `Cargo.lock` exists.
- Makes Cutefish DM activation explicit with `--enable-dm`; by default the existing display manager is left untouched.
- Preserves more of the previous display-manager enable/mask state and automatically attempts rollback if the DM transition fails.
- Adds GPU readiness checks for GBM EGL and OpenGL ES before DM switching, plus a dedicated interrupted-transaction recovery command.

## Included components

The default `full` profile builds the core desktop, recommended desktop integrations, Cutefish DM, and all optional built-in applications: Qt plugins, text editor, video player, calendar, calculator, clock, disk utility, preview, and system monitor.

The optional `cutefish-computer-use` MCP server is **not** included by default. Add `--with-computer-use` to build it. No AUR helper, AUR package, Chaotic-AUR repository, custom pacman repository, or package-signature bypass is used.

Runtime package dependencies include NetworkManager and a Wi-Fi supplicant, BlueZ, PipeWire/WirePlumber, UPower, power-profiles-daemon, UDisks2, portals, keyring and Xwayland. Installing packages does not force-enable NetworkManager or Bluetooth if another service is already managing the machine.

## Requirements and resource guidance

- x86_64 CachyOS/Arch Linux, systemd, pacman, a normal user with `sudo`, and network access.
- A GPU exposing KMS, GBM, EGL and OpenGL ES 2. A VM needs a 3D-enabled virtual GPU.
- Upstream requirements currently include Wayland 1.23+, wayland-protocols 1.39+, PipeWire 0.3.65+, CMake 3.22+, a C++20 compiler, Clang, and downloads for pinned Skia/PDFium sources and signed Zig/libghostty-vt archives.
- **Disk:** the preflight guard requires 45 GiB free for `full` or 35 GiB for `core` on the workspace filesystem. This is a conservative installer guard, not an upstream-published minimum.
- **Memory:** 8 GiB or more is recommended for a smoother full build. The installer automatically selects one Ninja job below 8 GiB, but Skia/PDFium may still run out of memory on a 4 GiB machine even with swap/ZRAM. Swap helps but is not equivalent to RAM.

The build fetches and compiles Skia and PDFium, so a first full build can take a long time. Keep the laptop on AC power and do not close the lid during compilation.

## TTY installation

Download both the ZIP and checksum file, or the TAR.GZ and checksum file, into the same directory. Verify the archive before extracting it.

### TAR.GZ route

```bash
cd ~/Downloads
sha256sum --check --ignore-missing cutefish-cachyos-installer-0.1.4.sha256
tar -xzf cutefish-cachyos-installer-0.1.4.tar.gz
cd cutefish-cachyos-installer
chmod +x install.sh doctor.sh rollback.sh uninstall.sh recover.sh scripts/*.sh
./doctor.sh --preflight
./install.sh --profile full --jobs 1 --no-switch
./doctor.sh --dm-ready
./scripts/configure.sh
```

### ZIP route

```bash
cd ~/Downloads
sha256sum --check --ignore-missing cutefish-cachyos-installer-0.1.4.sha256
unzip -o cutefish-cachyos-installer-0.1.4.zip
cd cutefish-cachyos-installer
chmod +x install.sh doctor.sh rollback.sh uninstall.sh recover.sh scripts/*.sh
./doctor.sh --preflight
./install.sh --profile full --jobs 1 --no-switch
./doctor.sh --dm-ready
./scripts/configure.sh
```

The command above performs a full `pacman -Syu`, installs the required package set, runs the static and isolated safety regression tests, clones official upstream repositories, fetches signed/pinned dependencies and builds in the upstream order. It deliberately leaves the current display manager unchanged. After the build succeeds, check `./doctor.sh --dm-ready`; only if there are no blocking failures, run `./scripts/configure.sh` to save the previous DM state and enable Cutefish DM for the next boot. It does **not** start a display manager while you are in the installer TTY. Then reboot:

```bash
sudo systemctl reboot
```

### Core profile

The core profile keeps the required desktop, file manager, icon/wallpaper data, Settings, Terminal, portal backend and Cutefish DM. It skips the extra applications and Qt integration:

```bash
./install.sh --profile core --jobs 1 --no-switch
./doctor.sh --dm-ready
./scripts/configure.sh
```

The `full` profile is the default. `--with-computer-use` is an independent opt-in for the MCP server and requires Rust/Cargo plus network access to crates.io.

## Options

```bash
./install.sh --help
./install.sh --profile full --jobs 1 --no-switch
./install.sh --profile core --jobs 1
./install.sh --with-computer-use --jobs 1
```

Environment overrides:

```bash
JOBS=1 ./install.sh
CUTEFISH_WORKDIR="$HOME/build/cutefish" ./install.sh
WITH_COMPUTER_USE=1 ./install.sh
```

`CUTEFISH_WORKDIR` must be an absolute path on a filesystem with sufficient free space. Workspace directories and state are private to the calling user.

## Management and recovery

```bash
./doctor.sh                    # installed desktop / GPU / service diagnostics
./doctor.sh --preflight        # host, disk, memory and workspace check
./doctor.sh --dm-ready         # strict checks before enabling Cutefish DM
./scripts/status.sh            # source commits, fingerprints and manifests
./scripts/build.sh             # resume selected build from saved configuration
./scripts/build.sh --clean-state  # invalidate build fingerprints and rebuild
./scripts/update.sh            # fast-forward official sources and rebuild
./rollback.sh                  # restore the previous DM/default target
./recover.sh --dry-run         # inspect an interrupted file-install transaction
./recover.sh                   # interactively undo interrupted file replacements
./uninstall.sh --dry-run       # preview manifest-driven removal
./uninstall.sh                 # rollback DM and remove tracked, unowned files
```

Logs, source checkouts, fingerprints and manifests are stored in `~/.cache/cutefish-cachyos/`. The installer prints the active log path.

If a component build fails, read the first compiler/CMake error in the log, correct the missing dependency or source problem, then rerun `./scripts/build.sh`. Successfully installed components with matching source/configuration fingerprints are skipped.

If power is lost during a privileged staged file replacement, run `./recover.sh` before another build. New root-owned journals and backups are stored outside the user-writable workspace in `/var/lib/cutefish-cachyos-installer/transactions/`; recovery also detects legacy workspace transactions from 0.1.0–0.1.2. It validates journal paths and content fingerprints before restoring backups or removing files created by the interrupted transaction. Do not delete transaction directories manually until recovery is complete.

## Display-manager safety

The default install leaves the current display manager unchanged. With `--enable-dm`, the installer:

1. verifies the Cutefish binaries/session, logind, DRM/KMS, GBM EGL and OpenGL ES;
2. checks/creates the unprivileged `cutefish-greeter` account without taking over an unexpected home directory;
3. snapshots the previous display-manager alias, enabled/masked state, active state and default systemd target under `/var/lib/cutefish-cachyos-installer/`;
4. disables the old DM only after the snapshot is stored;
5. enables `cutefish-dm.service` for the next boot and verifies `display-manager.service` points to it;
6. automatically attempts rollback if the transition fails.

If graphical login fails, switch to a TTY (usually Ctrl+Alt+F2/F3), log in as your regular user, enter the extracted installer directory, then run:

```bash
./rollback.sh
sudo systemctl reboot
```

The installer does not start Cutefish DM in the middle of the TTY build. See [Recovery](docs/RECOVERY.md) for an emergency fallback.

## Uninstall behavior

The uninstaller removes only files recorded in installer/CMake manifests, after path validation. It skips files owned by pacman. Files under `/etc` are preserved by default; `--purge-etc` opts in to manifest-tracked `/etc` removal. Installed pacman dependencies, upstream source checkouts, logs, greeter account and rollback snapshot are deliberately retained for inspection and recovery.

## Upstream basis and limitations

This installer follows the current official sources, repository list, requirements, build order, and signed terminal bootstrap documented by Cutefish:

- <https://cutefish.org/docs/building/>
- <https://cutefish.org/docs/architecture/>
- <https://github.com/cutefishos>

Upstream documents Debian 13 as its development/test platform. Arch/CachyOS package names are mapped in `config/`; rolling-release ABI/compiler changes can still require fixes. The installer has static and mocked safety tests, but it has **not** been end-to-end compiled or boot-tested on your laptop. Successful package resolution, Skia/PDFium compilation, PAM authentication, compositor startup and display-manager login must still be confirmed on real CachyOS hardware.

## License

Installer code: MIT. Cutefish components retain their respective upstream licenses; this project does not relicense them.
