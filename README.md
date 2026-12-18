# CachyOS + Cutefish automation

Repository layout:

- `scripts/00-prepare-cachyos.sh` — CPU-ISA-aware CachyOS repository, mirror, optional Multilib/Chaotic-AUR/paru, and upgrade preparation script.
- `installer/` — Cutefish CachyOS installer source, version **0.2.0**.
- `releases/0.1.4/` & `releases/0.2.0/` — release archives (`0.1.4` retained for history; `0.2.0` is current).
- `docs/` — audit notes, engineering decision log (`docs/ENGINEERING-DECISIONS.md`), and upstream map (`docs/UPSTREAM-MAP-2026-12-18.md`).
- `SHA256SUMS` — SHA-256 checksums for release archives.

## Recommended order

1. Review `scripts/00-prepare-cachyos.sh` (or preview with `--dry-run`) before running it as a regular user:

   ```bash
   ./scripts/00-prepare-cachyos.sh --dry-run
   ./scripts/00-prepare-cachyos.sh
   ```

2. Review `docs/ENGINEERING-DECISIONS.md` and `docs/UPSTREAM-MAP-2026-12-18.md`.
3. Verify release archives if using packaged archives from `releases/`:

   ```bash
   sha256sum --check SHA256SUMS
   ```

4. Follow [installer/README.md](installer/README.md) for the Cutefish installation workflow:

   ```bash
   cd installer
   ./doctor.sh --preflight
   ./install.sh --profile full --jobs 1 --no-switch
   ./doctor.sh --dm-ready
   ./scripts/configure.sh
   ```

## Important

Passing static, namespace, and isolated overlayfs integration tests is **not** proof of a complete 20-component compilation, PAM login, or graphical Wayland boot on every machine. Full compilation, Cutefish DM startup, and Wayland login must still be validated on the target CachyOS hardware. Keep a working TTY and a recovery path (`./recover.sh`, `./rollback.sh`).
