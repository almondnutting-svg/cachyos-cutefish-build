# Validation strategy

## Local/static checks

```bash
./tests/test-static.sh
```

The suite checks Bash syntax, profile/build-order consistency, Arch package and pkg-config mapping, path traversal rejection, symlink escape rejection, special-file rejection, file ownership fingerprints, legacy-manifest migration, ownership-ledger snapshot validation, workspace lock inheritance/concurrency, shallow Git fast-forward updates, DM snapshot parsing, and official Git origin validation. Tests use temporary directories and mocks; they do not modify `/usr`, pacman state, systemd or the active display manager.

CI runs Bash syntax checks and ShellCheck. ShellCheck is recommended locally when available:

```bash
shellcheck -x -S warning install.sh doctor.sh rollback.sh uninstall.sh recover.sh scripts/*.sh scripts/lib/*.sh tests/*.sh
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
