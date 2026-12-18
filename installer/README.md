# Cutefish CachyOS Installer

**Revision 0.2.0 — source-based installer for current upstream Cutefish Wayland on x86_64 CachyOS/Arch Linux.**

This project builds official Cutefish repositories from source and installs the selected components into `/usr`. It is designed to be launched by a normal user from a TTY; `sudo` is requested only for pacman and narrowly scoped system operations.

> **Read before running:** Cutefish is its own Wayland compositor, not a desktop session inside Niri, Hyprland, KWin, Mutter or X11. It needs kernel modesetting plus a working EGL/OpenGL ES 2 driver. The full source build is heavy. The installer does not promise that every rolling CachyOS snapshot or every GPU will work.

## What 0.2.0 changes

See [CHANGELOG.md](CHANGELOG.md), [../docs/ENGINEERING-DECISIONS.md](../docs/ENGINEERING-DECISIONS.md), and [../docs/UPSTREAM-MAP-2026-12-18.md](../docs/UPSTREAM-MAP-2026-12-18.md) for the complete technical record.

- **Fixed privilege tests & transaction root validation:** Removed broken non-root `sudo` mock behavior in `tests/test-static.sh` that caused `./install.sh` to fail at Step 2 (`Could not create root-owned transaction directory`), and added isolated `unshare -Ur` / `unshare -Urm` overlayfs tests.
- **Added validated `/etc` staging & `icons` manifest synthesis:** Upstream `cutefish-core`, `cutefish-compositor`, `cutefish-dm`, and `calendar` install files into `/etc` (`/etc/pam.d/`, `/etc/fonts/conf.d/`, `/etc/xdg/autostart/`), and `icons` installs via CMake `install(SCRIPT ...)`. Both are now cleanly staged, validated, fingerprinted, and protected by `--purge-etc` on uninstall.
- **Added Arch/CachyOS PAM compatibility for `cutefish-dm`:** Ships reviewed patch `patches/cutefish-dm/0001-arch-pam-system-auth.patch` so `cutefish-dm` uses `system-login`/`pam_unix`/`pam_systemd` instead of Debian's missing `common-auth`.
- **Corrected Arch/CachyOS package & toolchain mappings:** Uses `libxkbcommon` (not `xkbcommon`), handles `zlib-ng-compat` providing `zlib` without conflict, adds `bzip2`, `xz`, `binutils`, `inter-font`, `/usr/lib/qt6/bin` (`qtpaths6`), and builds SHA-256 verified `lzfse-1.0` (`scripts/fetch-lzfse.sh`) for `filemanager` if not already installed.
- **Fixed `doctor.sh` GPU check and `configure.sh` active-session safety:** Uses `eglinfo -p gbm` (not `--display gbm`), fixes `configure.sh` single-quote syntax, and removes `--now` from `configure.sh` so enabling Cutefish DM for next boot never kills your running desktop session.
- **Low-memory `/tmp` protection:** Redirects `TMPDIR` to `$CUTEFISH_WORKDIR/tmp` on disk rather than a small `/tmp` tmpfs, and enforces `--jobs` across CMake, Ninja, Make, Zig, and Cargo.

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

### From the repository checkout (recommended)

```bash
cd ~/cachyos-cutefish-build/installer
./doctor.sh --preflight
./install.sh --profile full --jobs 1 --no-switch
./doctor.sh --dm-ready
./scripts/configure.sh
```

### From release archives (TAR.GZ / ZIP)

```bash
cd ~/Downloads
sha256sum --check --ignore-missing cutefish-cachyos-installer-0.2.0.sha256
tar -xzf cutefish-cachyos-installer-0.2.0.tar.gz   # or: unzip -o cutefish-cachyos-installer-0.2.0.zip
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

Upstream documents Debian 13 as its development/test platform. Arch/CachyOS package names are mapped in `config/` and reviewed compatibility patches live in `patches/`; rolling-release ABI/compiler changes (such as Clang 23 and FFmpeg 9.1 on current CachyOS) can still expose upstream build issues. Static, namespace, and isolated overlayfs integration tests all pass, and `lzfse-1.0` + `cutefish-dm` PAM patching were compiled/verified, **but a complete 20-component Cutefish CMake/Skia/PDFium build, live host installation, and graphical Cutefish DM login have NOT yet been executed on this hardware.**

## License

Installer code: MIT. Cutefish components retain their respective upstream licenses; this project does not relicense them.
