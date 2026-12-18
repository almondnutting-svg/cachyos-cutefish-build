# Migrating to Cutefish CachyOS Installer 0.1.4

This guide covers an in-place migration from installer releases 0.1.0 through 0.1.3.

1. Extract 0.1.4 into a **new** directory. Do not overwrite an installer directory that is currently running.
2. Keep `~/.cache/cutefish-cachyos/`. It contains official source checkouts, build outputs, manifests, fingerprints and logs. Do not delete it during migration.
3. Run `./doctor.sh --preflight` first. If an interrupted transaction is reported, inspect it with `./recover.sh --dry-run`; run `./recover.sh` only after reviewing the proposed recovery.
4. Releases 0.1.0–0.1.3 may have path-only manifests without content fingerprints. If you recognize the files as belonging to the old installer, pass `--trust-legacy-manifests` to `install.sh` or `scripts/update.sh` for the migration. This option cannot prove that an old file has not been edited; use it only when you recognize the old installer-owned files. Pacman-owned paths remain blocked.
5. Legacy path-only manifest trust applies only to paths explicitly recorded by old durable installer manifests. Files already recorded in the new fingerprint ledger cannot be downgraded to the legacy policy. Once reinstalled by 0.1.4, files enter the content-fingerprint ownership ledger; later upgrades and uninstalls preserve files whose contents or symlink targets have changed since installation.
6. The changed installer fingerprint intentionally rebuilds selected components once. Keep the old manifests, workspace and logs until the new desktop is verified.
7. Display-manager activation is not automatic. First build without switching, verify `./doctor.sh --dm-ready`, then run `./scripts/configure.sh`. The original display-manager snapshot is stored under `/var/lib/cutefish-cachyos-installer/`.
8. New file-install transactions are stored in `/var/lib/cutefish-cachyos-installer/transactions/`. Recovery still recognizes legacy workspace transactions from 0.1.0–0.1.2. A legacy journal entry without a fingerprint may be ambiguous; 0.1.4 preserves the destination and journal for manual review rather than guessing.
9. If no valid display-manager snapshot exists, a normal `./rollback.sh` will not alter an unrelated display manager or default boot target. `--emergency-multi-user` is a deliberate TTY-only emergency action, not a normal rollback.
