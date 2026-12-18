# Security policy

## Supply chain

The installer clones source from the official `cutefishos` GitHub organization and verifies every selected checkout's expected origin and valid Git HEAD before building/updating. The source revision is recorded in a lock file and component fingerprints. Source code is not treated as trusted merely because the repository is official: builds run as the regular user, not root.

The Zig and libghostty-vt archives are checked with the minisign public keys listed in the current Cutefish build guide, and `lzfse-1.0` (`scripts/fetch-lzfse.sh`) is checked by pinned SHA-256 digest when not already provided by an Arch/AUR package. Archive member paths are checked before extraction. The installer does not add third-party pacman repositories, import unknown signing keys, disable package signature verification, or invoke AUR helpers/Chaotic-AUR automatically.

## Privileged installation

Upstream CMake install scripts are never run as root. The regular user creates a DESTDIR stage. The installer validates manifest paths (under `/usr` or `/etc`), symlink targets, file types, duplicates and pacman ownership before making changes. Files are installed one at a time through atomic temporary paths, with backups and a journal. New journals and backups are stored outside the user-writable workspace under `/var/lib/cutefish-cachyos-installer/transactions/`, in root-owned mode-0700 directories. Recovery also supports the legacy workspace location used by 0.1.0–0.1.2. Journal paths, backup ownership/modes, content fingerprints, symlinks and package ownership are checked before recovery mutates a file.

Uninstall paths are revalidated and restricted to `/usr` and `/etc`; `/etc` is opt-in (`--purge-etc`) and preserved by default. Pacman-owned files are never removed by the uninstaller. The ownership ledger stores file hashes or symlink-target hashes; modified files are preserved rather than removed.

## Display manager

Cutefish DM is not enabled unless the operator specifies `--enable-dm` or runs `./scripts/configure.sh`. A root-only snapshot is created before disabling the previous manager. A failed transition triggers an automatic rollback attempt. A manual `./rollback.sh` command remains available from a TTY.

## Reporting

Report the installer version, failing component and relevant log. Remove usernames, hostnames, IP addresses, tokens and other private information before sharing logs.
