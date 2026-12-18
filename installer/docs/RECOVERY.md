# Recovery and rollback

## Component build failure

1. Keep the workspace. Logs are under `~/.cache/cutefish-cachyos/logs/` and the installer prints the active log path.
2. Read the first CMake/compiler error, not only the final `ninja: stopped` line.
3. Correct the missing package/source issue and rerun `./scripts/build.sh`. Completed matching components are skipped.
4. Use `./scripts/build.sh --clean-state` only when you intentionally want to invalidate fingerprints; installed files are not removed by that option.

## Power loss or interrupted staged installation

New staged-install journals and backups are kept outside the user-writable workspace, under the root-owned directory:

```text
/var/lib/cutefish-cachyos-installer/transactions/.install-transaction.*
```

The recovery helper also detects the old workspace location (`~/.cache/cutefish-cachyos/.install-transaction.*`) for migrations from installer 0.1.0–0.1.2. Do not move or delete either location manually.

Inspect first:

```bash
./recover.sh --dry-run
```

Then recover interactively:

```bash
./recover.sh
```

The recovery helper validates every recorded path, refuses paths outside `/usr`, preserves pacman-owned files, restores backed-up files and removes files newly created by the interrupted transaction. Legacy 0.1.0/0.1.1 journal entries do not contain staged fingerprints; when a destination is present and its state is ambiguous, recovery preserves it and retains the journal for manual review instead of guessing whether it is a partial install or a user edit. A transaction directory without a usable journal is removed only when it is completely empty; non-empty unknown data is preserved for manual inspection. Do not manually delete transaction directories before recovery.

## Cutefish DM fails to start

Switch to a TTY (usually Ctrl+Alt+F2/F3), log in as your regular user and enter the extracted installer directory:

```bash
./rollback.sh
sudo systemctl reboot
```

The snapshot is stored at `/var/lib/cutefish-cachyos-installer/display-manager.before-cutefish`. It records the previous display-manager alias, enable/mask state, active state and default target. It is protected by a root-owned 0700 directory and 0600 file.

If the snapshot is missing, rollback first checks whether `display-manager.service` actually points to Cutefish DM, whether `cutefish-dm.service` is enabled, or whether it is active. If none of those conditions is true, rollback is a no-op. If Cutefish DM is selected/active but the snapshot is missing, rollback refuses to change anything by default because it cannot safely guess the previous display manager. Only when you explicitly request a TTY-only emergency boot, run `./rollback.sh --emergency-multi-user`; this disables Cutefish DM and selects `multi-user.target`. An invalid (present but malformed) snapshot is treated as a hard error and is not silently replaced.

## Diagnostics

```bash
./doctor.sh
./doctor.sh --dm-ready
systemctl status cutefish-dm.service --no-pager -l
journalctl -b -u cutefish-dm.service --no-pager
journalctl -b -p err --no-pager
```

## Manual emergency TTY fallback

If the installer directory is unavailable:

```bash
sudo systemctl disable --now cutefish-dm.service || true
sudo systemctl set-default multi-user.target
sudo systemctl reboot
```

Then re-enable your previous display manager manually using its actual service name. Do not assume it is SDDM; it may be another manager.

## Uninstall

Preview the manifest-based removal:

```bash
./uninstall.sh --dry-run
```

Then uninstall:

```bash
./uninstall.sh
```

The uninstaller first rolls back the display manager, removes only validated manifest-tracked files not owned by pacman, and preserves `/etc` by default. It refuses to proceed if the active/enabled Cutefish DM has no trustworthy rollback snapshot. `--purge-etc` explicitly opts in to removal of manifest-tracked `/etc` files. Pacman packages, upstream checkouts, logs, greeter account and rollback snapshot are retained. Review these before manually deleting them.
