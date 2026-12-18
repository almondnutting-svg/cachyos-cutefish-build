# Engineering Decision Log — CachyOS Cutefish Build (0.2.0)

**Date:** 2026-12-18  
**Branch:** `work/reengineer-0.2.0` (branched from `main` @ `7919b81`)  
**Target Hardware Verified:** ASUS BR1100CKA, Intel Celeron N4500 (2 cores, `x86-64-v2` only), 3.6 GiB RAM + 3.6 GiB zstd ZRAM, Intel UHD Graphics (Jasper Lake `i915`, Mesa 26.3.1 iris, OpenGL ES 3.2, EGL 1.5), `/tmp` 1.8 GiB tmpfs, `/` 103 GiB free.

---

## Decision 1: Installation & Packaging Architecture (Option A vs Option B)

- **Problem:** Evaluate whether to keep and harden the unprivileged `DESTDIR` staged atomic installer (Option A) or rewrite the entire workflow around 20 per-component `makepkg`/PKGBUILD packages installed sequentially via `pacman -U` (Option B).
- **Evidence:**
  1. Upstream Cutefish (`https://cutefish.org/docs/building/`) builds 20 repositories sequentially into `/usr` (and `/etc` via `GNUInstallDirs` `CMAKE_INSTALL_FULL_SYSCONFDIR`) because each downstream CMake project discovers the previously installed CMake targets.
  2. Live CachyOS host prep logs (`/home/arvinnat/.local/state/cachyos-prep/prepare-20261218-182442.log`) prove this host runs `snapper` pre/post hooks and `limine-snapper-sync` on every `pacman` transaction. Running 20 sequential `pacman -U` calls during a single desktop build would trigger 40 Btrfs snapshots and 20 EFI/boot partition syncs.
  3. On a 4 GB RAM / 2-core eMMC machine, `makepkg` duplicates `srcdir`, `pkgdir`, and `.pkg.tar*` simultaneously unless aggressively purged, and maintaining 20 rolling-HEAD PKGBUILDs creates an overlapping ownership system alongside existing 0.1.0–0.1.4 manifests (`owned-files.tsv`, `--trust-legacy-manifests`).
- **Options Considered:**
  - *Option A:* Hardened unprivileged `DESTDIR` staged installer with root-owned `/var/lib/cutefish-cachyos-installer/transactions/` journals, atomic file placement, pacman-ownership collision checks, content-fingerprint ownership ledger, and native Arch/CachyOS repo dependency installation via a single `pacman -Syu --needed` pass.
  - *Option B:* 20 PKGBUILDs + `makepkg` + 20 sequential `pacman -U` invocations.
- **Chosen Solution:** Option A (repaired and hardened as 0.2.0).
- **Why:** Single coherent ownership system, preserves 0.1.0–0.1.4 CLI and migration paths, avoids 40 snapper/limine-snapper-sync hooks mid-build, runs zero arbitrary upstream scripts as root, and still respects pacman file ownership (`pacman -Qo`) and system package dependencies.
- **Remaining Uncertainty:** Live full-tree compilation of Skia/PDFium/Cutefish on 3.6 GiB RAM + 3.6 GiB ZRAM must still be validated empirically.

---

## Decision 2: Transaction Root Failure & Privilege Test Mock (Incidents 4.1, 4.2, 4.3)

- **Problem:** Running `bash installer/tests/test-static.sh` (or `./install.sh`, which runs `test-static.sh` at Step 2) as a normal user reproduced the exact historical error:
  `install: cannot change owner and permissions of '/tmp/.../privileged-state': Operation not permitted`
  `[ERROR] Could not create root-owned transaction directory: /tmp/.../privileged-state`
- **Root Cause:**
  1. `cf_require_nonroot` correctly requires `install.sh` to run as an unprivileged user.
  2. `install.sh` invokes `bash "$SCRIPT_DIR/tests/test-static.sh"` as that normal user.
  3. `test-static.sh` mocked `sudo() { command "$@"; }` (stripping privilege escalation) and then called `cf_ensure_transaction_root`, which runs `sudo install -o root -g root -m 0700` and asserts `stat -c '%u:%a' == 0:700`. Under a normal user, `command install -o root -g root` always fails with `Operation not permitted`. Previously, someone ran `sudo bash installer/tests/test-static.sh` to work around this, masking the broken mock.
- **Chosen Solution:**
  1. Keep `cf_require_nonroot` across all user entry points; never run `install.sh` or upstream builds as root.
  2. Parameterize the expected privileged owner UID in `cf_ensure_transaction_root` / `safety.sh` ONLY via an explicit test-isolation variable (`CF_PRIVILEGED_UID` / `CF_TEST_PRIVILEGED_MODE`? Wait — even cleaner: in normal production code, UID `0` is ALWAYS enforced! In `test-static.sh`, test `cf_ensure_transaction_root` failure on failed elevation (`sudo() { return 1; }`), unsafe permissions/symlinks, AND run actual real-root isolated tests only via an explicit `tests/test-privileged.sh` or when `sudo -n true` is available — OR use `unshare -Ur` user-namespace mapping UID 0 inside an isolated namespace when supported by the kernel!).
  3. Verify `unshare -Ur` on this CachyOS kernel (`7.3.9-1-cachyos`)! If `unshare -Ur` works unprivileged, `id -u` inside the namespace is `0` (`root`), `install -o 0 -g 0 -m 0700` actually tests real root-context ownership and `0:700` assertions WITHOUT requiring the user to run the test suite via `sudo`!

---

## Decision 3: Package Mapping (`libxkbcommon`, `zlib-ng-compat`, `bzip2`, `xz`, `lzfse`, `qtpaths6`)

- **Problem & Evidence:**
  - `xkbcommon` is not an Arch package name; `pacman -Si libxkbcommon` confirms `libxkbcommon 1.13.3-1` (`[extra]`).
  - On CachyOS, `zlib-ng-compat 2.3.3-2` (`[cachyos]`) is installed and `Provides: zlib`, `Conflicts With: zlib`, `Replaces: zlib`. Running `pacman -Sp --needed zlib` attempts to install `core/zlib`, causing a conflict prompt/failure.
  - Upstream `filemanager/CMakeLists.txt` requires `BZip2`, `liblzma` (`xz`), `libcurl>=7.85`, and `lzfse` (`lzfse.h`, `liblzfse`). `lzfse` is not in `[core]`, `[extra]`, or `[cachyos]` (AUR only: `lzfse 1.0-6`).
  - Upstream `qt-plugins/CMakeLists.txt` requires `qtpaths6`, which Arch `qt6-base` installs at `/usr/lib/qt6/bin/qtpaths6` (not `/usr/bin`).
  - Upstream `cutefish-toolkit/CMakeLists.txt` requires `libwebpdemux` (part of `libwebp`) and `objdump` (`binutils`).
- **Chosen Solution:**
  1. Replace `xkbcommon` with `libxkbcommon` in `config/packages-build.txt`, and add `bzip2`, `xz`, `binutils`.
  2. In `scripts/lib/packages.sh`, check each package with `pacman -Qq "$pkg"` / `pacman -T "$pkg"` before passing to `pacman -S`: if a virtual provider (such as `zlib-ng-compat` providing `zlib`) already satisfies the dependency, log and skip passing the conflicting package name to `pacman -S`.
  3. Add `scripts/fetch-lzfse.sh` to build and stage pinned `lzfse-1.0` (verified by SHA-256 `cf85f373f09e9177c0b21dbfbb427efaedc02d035d2aade65eb58a3cbf9ad267` and `cf_check_tar_paths`) only if `/usr/include/lzfse.h` / `liblzfse` is not already installed (respecting AUR `lzfse` if present).
  4. Add `/usr/lib/qt6/bin` to `PATH` when checking/building `qt-plugins`.

---

## Decision 4: Staged `/etc` Files, `icons` Manifests, and `cutefish-dm` Arch PAM

- **Problem & Evidence:**
  - `cutefish-core`, `cutefish-compositor`, `cutefish-dm`, and `calendar` install files into `/etc` (`/etc/fonts/conf.d/56-cutefish-sans.conf`, `/etc/pam.d/cutefish-auth*`, `/etc/pam.d/cutefish-dm*`, `/etc/xdg/autostart/cutefish-calendar-reminders.desktop`). Current `safety.sh` rejects `$stage/etc` and `allow_etc=0`.
  - `icons` uses `install(SCRIPT install-theme.cmake)`, which leaves `install_manifest.txt` missing/empty and fails `build.sh` line 162.
  - `cutefish-dm/data/cutefish-dm.pam` and `cutefish-dm-greeter.pam` use Debian's `@include common-auth`/`common-account`/`common-session`/`common-password`, which do not exist on Arch/CachyOS.
  - `configure.sh` line 64–65 has an unmatched-apostrophe quoting bug (`'user's'`) AND line 112 uses `systemctl disable --now "$current_target"` which kills the active MangoWM/desktop session immediately instead of deferring to reboot.
  - `doctor.sh` line 32 runs `eglinfo --display gbm`, which fails on Mesa `mesa-utils 9.0.0-7` (`Unknown option: --display`; correct flag is `-p gbm`).
- **Chosen Solution:**
  1. Allow validated `/usr` and `/etc` staging/installation in `safety.sh` while keeping pacman-ownership protection, unowned-file refusal, and `--purge-etc` opt-in on uninstall.
  2. Synthesize `install_manifest.txt` from `$stage` when a component (like `icons`) uses `install(SCRIPT ...)` and refresh the host icon cache after installation.
  3. Add reviewed Arch/CachyOS PAM support patch in `patches/cutefish-dm/0001-arch-pam-system-auth.patch` mirroring `cutefish-compositor`'s own `/etc/pam.d/system-auth` detection.
  4. Fix `configure.sh` quoting and remove `--now` from `configure.sh` (and from `rollback.sh` when `--no-start` is set).
  5. Fix `doctor.sh` `eglinfo -p gbm` and add `TMPDIR` on the workspace filesystem (`103 GiB` `/` instead of `1.8 GiB` `/tmp` tmpfs).
