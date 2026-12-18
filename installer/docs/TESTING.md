# Validation strategy

## Local/static and isolated integration checks

```bash
./tests/test-static.sh
./tests/test-integration.sh
```

`tests/test-static.sh` checks Bash syntax, profile/build-order consistency, Arch package and pkg-config mapping (including `libxkbcommon`, `zlib-ng-compat` provider filtering, and `qtpaths6`), path traversal rejection, symlink escape rejection, special-file rejection, file ownership fingerprints, legacy-manifest migration, failed-elevation handling, real UID-0 `unshare -Ur` transaction/ledger checks, workspace lock inheritance/concurrency, shallow Git fast-forward updates, DM snapshot parsing, `cutefish-dm` PAM patch application, `00-prepare-cachyos.sh --dry-run`, and official Git origin validation.

`tests/test-integration.sh` runs `--help` checks across all entry points and executes an isolated `unshare -Urm` `userxattr` overlayfs suite over `/usr`, `/etc`, and `/var/lib` verifying real `pacman -Qo` collision checks, `/usr` + `/etc` staging, setuid stripping, upgrade replacement, user-modified `/etc` preservation, mid-transaction rollback, stale-transaction blocking, and `icons` manifest synthesis without altering the host system.

CI runs both suites and ShellCheck at warning severity:

```bash
shellcheck -x -S warning ../scripts/00-prepare-cachyos.sh install.sh doctor.sh rollback.sh uninstall.sh recover.sh scripts/*.sh scripts/lib/*.sh tests/*.sh
```

## On-system checks

Before a build:

```bash
./doctor.sh --preflight
```

After installing without DM activation:

```bash
./doctor.sh
./doctor.sh --dm-ready
```

After enabling DM and rebooting, verify a successful greeter login into the Cutefish Wayland session, audio, networking, removable storage, file portals, screen sharing and Xwayland applications.

## Test limitations

The static suite is not an end-to-end compiler test. It cannot prove that current rolling Arch dependencies, Skia/PDFium, Cargo crates, PAM, GPU GBM EGL, the compositor or the display manager all work together. A full build and graphical boot still require a real CachyOS/Arch machine with sufficient disk/RAM and supported graphics hardware. The project has not been boot-tested on every device or on the user's laptop.


The normal `./install.sh` workflow runs `tests/test-static.sh` automatically after installing the build tools and before cloning/building upstream sources. This avoids requiring Git/Python on a minimal TTY before pacman has installed the dependencies.


## Privileged transaction storage (0.1.4+)

- New journals and backups are stored under `/var/lib/cutefish-cachyos-installer/transactions` in root-owned mode-0700 directories.
- Recovery rejects a symlinked or incorrectly owned/mode transaction root.
- Recovery supports only the protected root store and the known legacy workspace store; arbitrary journal locations are rejected.
- Legacy transactions from 0.1.0–0.1.2 remain recoverable before the new root store is used.
