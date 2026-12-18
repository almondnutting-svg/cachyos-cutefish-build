# Cutefish CachyOS Installer 0.1.4 — Final Review Notes

This report describes the checks performed on the source archive supplied for the 0.1.0/0.1.1 line and the resulting 0.1.4 source tree. It is not a certification that the installer will build or boot successfully on every CachyOS installation.

## Scope

- Compared the supplied 0.1.0 and 0.1.1 archive contents and checksums.
- Reviewed the shell entry points, source checkout/update logic, component/package manifests, CMake staging/install path, terminal bootstrap, display-manager configuration, rollback, recovery and uninstaller.
- Ran Bash syntax checks and the project's isolated static/regression test suite.
- Checked the component model, build requirements and signed Zig/libghostty-vt bootstrap against the current official Cutefish source-build guide.

## Corrected issue classes

### Shell and source management

- Validate official Git origin, working-tree cleanliness, branch/upstream and commit identity before building/updating.
- Update only by fast-forward; deepen shallow clones before checking ancestry; preflight selected repositories before advancing branches.
- Preserve user changes and unknown directories instead of deleting or silently adopting them.
- Serialize operations globally per user as well as per workspace, and validate both inherited lock descriptors.
- Persist build profile, job count and optional Computer Use choice for resume/update operations.

### Package and component correctness

- Use Arch package names separately from pkg-config module names (including `pcre2` / `libpcre2-8` and `libxcursor` / `xcursor`).
- Check the selected components' pkg-config modules, C++20 toolchain and upstream runtime/build requirements before long builds.
- Keep application repositories and their build/install manifests separate; Text Editor and System Monitor are distinct components.
- Keep Cutefish DM in both profiles, but do not activate it as a side effect of building.
- Build Computer Use only by explicit opt-in and remove Debian-specific Cargo configuration only from a temporary source export.

### Privileged file installation and recovery

- Never run upstream CMake install scripts with root privileges. Build and stage as the normal user, validate the staged tree/manifest, then install approved files through narrowly scoped privileged operations.
- Reject path traversal, symlink escapes, special files, duplicate entries and pacman-owned collisions.
- Refuse to overwrite existing unowned files. Track installed file bytes and symlink targets with fingerprints; preserve files changed by the user.
- Store new root-owned transaction journals/backups outside the user-writable workspace at `/var/lib/cutefish-cachyos-installer/transactions/`, in root-owned mode-0700 directories. Continue to recognize legacy 0.1.0–0.1.2 workspace transactions.
- Recover only recognized transaction roots; validate journal paths, markers, backup ownership/modes and content fingerprints before modifying system paths.
- Preserve non-empty transaction directories that have no valid journal; clean committed transactions without undoing committed files.
- Keep uninstall restricted to validated paths, with `/etc` removal opt-in and pacman-owned files preserved.

### Display manager

- Save the prior display-manager alias, unit state and default target before changing systemd.
- Validate the Cutefish greeter account/home instead of taking over an unexpected one.
- Check KMS/DRM, GBM EGL, OpenGL ES, logind and Wayland requirements before activation.
- Keep build-only operation separate from DM activation. Missing rollback state does not trigger a guessed switch to `multi-user.target`; emergency TTY fallback must be explicitly requested.

### Bootstrap and resource handling

- Verify Zig and libghostty-vt archives using upstream minisign public keys; validate archive member/link paths before extraction.
- Keep unrecognized caches and pre-existing bootstrap directories intact; use a marked Zig cache and unique temporary staging/extraction directories.
- Cap Ninja, including helper invocations, to the selected job count; default to one job below 8 GiB effective memory.

## Tests performed in this environment

- `bash -n` over all 20 shell scripts.
- `bash tests/test-static.sh` including tests for build order/component separation, Arch package mapping, path traversal, symlink escape, special-file rejection, package ownership collision, file fingerprints, legacy migration opt-in, untrusted workspace preservation, protected transaction directory validation, root-store/legacy recovery references, lock inheritance/concurrency, Git origin validation, shallow-clone fast-forward and safe display-manager fallback.
- Archive integrity and SHA-256 verification for the supplied input archives were checked during the prior audit.

## Not performed / residual uncertainty

- ShellCheck was not available in this environment.
- No full CMake/Skia/PDFium/Qt application build was run on CachyOS.
- No real hardware test was performed on the ASUS BR1100CKA or any other Jasper Lake device.
- No real graphical login, suspend/resume, audio, Wi-Fi, portals, multi-monitor or application smoke test was performed.
- The first full source build still depends on current upstream Git heads and current Arch/CachyOS package snapshots. Official upstream states that its source-build instructions are developed/tested on Debian 13; other distributions must provide equivalent library versions.

## Operating recommendation

Run the preflight, build with `--jobs 1 --no-switch`, then run `doctor.sh --dm-ready`. Only if every readiness check passes should `scripts/configure.sh` save the rollback snapshot and enable Cutefish DM for the next boot. Keep the installer workspace and logs until successful login and basic desktop checks are complete.

## 0.1.4 regression review

Additional final checks performed for this revision:

- Global lock blocks a second operation even when it chooses a different workspace; nested installer scripts must validate both inherited lock file descriptors.
- Current build-directory CMake manifests are never accepted as historical ownership evidence, even with the legacy migration flag. Durable state manifests remain the only legacy ownership source.
- Display-manager rollback validates that the current alias still points to Cutefish or the exact previous target saved in the snapshot. It refuses regular-file aliases and unrelated DM changes; successful rollback consumes the one-time snapshot.
- Regression tests cover the above cases.

The static tests do not execute upstream Cutefish source builds, pacman transactions on a live CachyOS installation, real display-manager transitions, or graphical login. Those require a disposable CachyOS system/VM and then the target laptop. The upstream Cutefish build guide identifies Debian 13 as its tested development platform and requires a working KMS/EGL/OpenGL ES 2 stack; therefore a successful build/login on CachyOS hardware cannot be inferred from static tests alone.

## Final 0.1.4 archive verification

- Re-ran `bash -n` across all 20 shell scripts after the final documentation and maintenance cleanup.
- Smoke-tested `--help` for install, doctor, rollback, uninstall, recovery and update entry points.
- Re-ran `tests/test-static.sh` from the final source tree; all static and isolated safety tests passed.
- Rebuilt ZIP and TAR.GZ from the same final source tree, verified both archives' integrity and SHA-256 values, extracted both, confirmed their extracted trees are identical, then reran Bash syntax and the full static/regression suite from each extracted archive.
- ShellCheck was not installed in this execution environment. The repository CI workflow includes ShellCheck at error severity, but no CI run was performed here.
- No live pacman transaction, complete Cutefish CMake/Skia/PDFium build, systemd DM switch, or graphical login was performed. These remain explicit end-to-end tests for a disposable CachyOS system and then the target hardware.
