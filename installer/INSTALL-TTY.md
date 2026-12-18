# TTY installation — 0.1.4

Run every installer command as your normal user, **not** from a root shell and not with `sudo ./install.sh`. The installer requests sudo only for pacman and validated system operations.

## 1. Verify and extract

Download the TAR.GZ and matching `.sha256` file into `~/Downloads`, then run:

```bash
cd ~/Downloads
sha256sum --check --ignore-missing cutefish-cachyos-installer-0.1.4.sha256
tar -xzf cutefish-cachyos-installer-0.1.4.tar.gz
cd cutefish-cachyos-installer
chmod +x install.sh doctor.sh rollback.sh uninstall.sh recover.sh scripts/*.sh
```

The checksum must report `OK`. If it fails, do not extract or run that archive.

For ZIP, use `unzip -o cutefish-cachyos-installer-0.1.4.zip` instead of the TAR.GZ extraction command.

## 2. Preflight

```bash
./doctor.sh --preflight
```

Resolve every `[FAIL]` before proceeding. The `full` profile requires at least 45 GiB free on the workspace filesystem. A full source build is memory-intensive: 8 GiB RAM is recommended. With 4 GiB, even one build job plus swap/ZRAM may still be killed by the OOM manager; the build is resumable, but success cannot be guaranteed on that hardware. Keep the laptop connected to power.

## 3. Build and install without switching the display manager

For a new installation:

```bash
./install.sh --profile full --jobs 1 --no-switch
```

When migrating from installer 0.1.0, 0.1.1, 0.1.2 or 0.1.3 and you recognize the old installer-owned files, use this explicit legacy compatibility option:

```bash
./install.sh --profile full --jobs 1 --no-switch --trust-legacy-manifests
```

The legacy option is needed because earlier manifests recorded file paths but not content fingerprints. It allows only paths listed by those old manifests to be replaced; pacman-owned files remain blocked. Do not use it if you do not recognize the old installation.

The installer performs a full `pacman -Syu`, installs selected dependencies, runs isolated regression/security tests, fetches verified upstream sources, and builds components in official dependency order. A persistent global per-user lock prevents concurrent installer operations even when a different workspace path is selected. The full profile includes Qt plugins, Text Editor, Video Player, Calendar, Calculator, Clock, Disk Utility, Preview and System Monitor. Cutefish DM is built but **not enabled yet**.

If a build fails because of memory pressure or a compiler error, do not switch the display manager. Read the first failing command in the log path printed by the installer, address the error, then resume with:

```bash
./scripts/build.sh --jobs 1
```

The build resumes components whose source/configuration fingerprints and installed manifests still match.

## 4. Validate and enable Cutefish DM

Only after the install command finishes successfully:

```bash
./doctor.sh --dm-ready
```

Do not continue if it reports any `[FAIL]`. If all checks pass, create the rollback snapshot and enable Cutefish DM for the next boot:

```bash
./scripts/configure.sh
./doctor.sh
```

`configure.sh` does not start a display manager in the current TTY. It records the previous display-manager alias, enable/mask state and default target before changing systemd. Then reboot:

```bash
sudo systemctl reboot
```

## 5. Recovery from TTY

For an interrupted file-install transaction, inspect first and then recover:

```bash
./recover.sh --dry-run
./recover.sh
```

To restore the previous display manager and default target:

```bash
./rollback.sh
sudo systemctl reboot
```

If there is no valid rollback snapshot, normal rollback deliberately makes no change. `--emergency-multi-user` is an emergency TTY-only action; it does not restore the previous display manager because no valid snapshot exists.

Keep the extracted installer folder and `~/.cache/cutefish-cachyos/` until you have logged into Cutefish successfully and tested the desktop.
