# CachyOS + Cutefish automation

Repository layout:

- `scripts/00-prepare-cachyos.sh` — prepares CachyOS repositories and build tools.
- `installer/` — Cutefish CachyOS installer source, version 0.1.4.
- `releases/0.1.4/` — ZIP and TAR.GZ release archives.
- `docs/AUDIT-REPORT-0.1.4.md` — audit notes for this release.
- `SHA256SUMS` — checksums for the release archives.

## Recommended order

1. Review `scripts/00-prepare-cachyos.sh` before running it. It updates the system,
   enables Multilib and Chaotic-AUR, and installs `paru`.
2. Run the preparation script as a regular user (not root):

   ```bash
   chmod +x scripts/00-prepare-cachyos.sh
   ./scripts/00-prepare-cachyos.sh
   ```

3. Read `docs/AUDIT-REPORT-0.1.4.md`.
4. Verify the release archives from the repository root:

   ```bash
   sha256sum --check SHA256SUMS
   ```

5. Follow `installer/README.md` for the Cutefish installation workflow.

## Important

A passing static test suite is not proof of successful installation on every
machine. Full compilation, Cutefish DM startup, and Wayland login must still be
validated on the target CachyOS hardware. Keep a working TTY and a recovery path.
