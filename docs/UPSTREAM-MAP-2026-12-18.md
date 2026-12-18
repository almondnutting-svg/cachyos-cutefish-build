# Upstream Cutefish & CachyOS Verification Map (2026-12-18)

**Research Date:** 2026-12-18  
**Primary Upstream Sources:**
- <https://cutefish.org/>
- <https://cutefish.org/docs/building/>
- <https://cutefish.org/docs/architecture/>
- <https://github.com/cutefishos>
- <https://github.com/cutefishos/packaging>
- <https://wiki.cachyos.org/features/optimized_repos/>
- <https://wiki.cachyos.org/configuration/post_install_setup/>

## 1. Recorded Upstream Main Commits (2026-12-18)

| # | Repository | Need | Upstream `main` Commit SHA |
|---|---|---|---|
| 1 | `cutefish-toolkit` | Required | `d61e65a4d1e806b078921c23e8048b12b35441ae` |
| 2 | `cutefish-framework` | Required | `be411db8fbaa7716d855d4ea8ee973d523569737` |
| 3 | `qt-plugins` | Optional (full) | `cd204c6691456d5badbf57ffe03d4f03e7f368cd` |
| 4 | `icons` | Required | `e8cd78d458b1405aa50afa1074c360eed7d7faf5` |
| 5 | `cutefish-core` | Required | `5cece8d884e1e9eab81201c0266de2ad789ee316` |
| 6 | `cutefish-dm` | Built in both (opt-in activate) | `74936827cd2b37deabed0ce9b1d23c4579c46d97` |
| 7 | `filemanager` | Required | `8a17f18fec05e1625e82529f7fa8e155969679e6` |
| 8 | `terminal` | Recommended (core + full) | `de4a7082495167fc789096fc1e664983a28611c8` |
| 9 | `xdg-desktop-portal-cutefish` | Recommended (core + full) | `808dde7b0f2ffae9462ee72e23003b322ff069e6` |
| 10 | `settings` | Recommended (core + full) | `a1be8cdbb7c6020e7fa9ea8cc302fbc36d9ec373` |
| 11 | `system-monitor` | Optional (full) | `6b348d28500ab084959ca529d6367829db5fbc36` |
| 12 | `text-editor` | Optional (full) | `9594476a3349cb5f36385daa7c22f2ef97ca40ad` |
| 13 | `video-player` | Optional (full) | `fcc1e35d0d53978b30954b5060bdd4622a4e0d41` |
| 14 | `calendar` | Optional (full) | `ae3afb6bf663fbb445548f3acdc461019c94e2f8` |
| 15 | `calculator` | Optional (full) | `64108a808b11a234a04659680d50d75433e0e6fc` |
| 16 | `clock` | Optional (full) | `4f28562bd71477ca5660dfacb2d1144a08c9610a` |
| 17 | `disk-utility` | Optional (full) | `5a03e387e6211383c87da799d04ee2b39b4558c9` |
| 18 | `preview` | Optional (full) | `ae9b1e8c415bb0e5fd131cc8997d6cb55a009fb8` |
| 19 | `cutefish-compositor` | Required | `f01ce672a10fb04aa39c7c59c3af3a0f07b2f5b3` |
| 20 | `wallpapers` | Required | `d0e37fb7e9a6498b0d5f31c51a7df3facbae15c9` |
| Opt | `cutefish-computer-use` | Explicit opt-in (`--with-computer-use`) | `785bf14844d4e9e7b816f6a8bd29949a0b3b3e7b` |

## 2. External Pinned Dependencies

| Dependency | Consumer | Upstream Pin / Source | Verification Method |
|---|---|---|---|
| Skia | `cutefish-toolkit` | `chrome/m156` (`ea1e651d7a105f5ca327dfd65d28957957279e2e`) via `scripts/fetch-skia.sh` | Git revision + `bin/fetch-gn` |
| PDFium | `cutefish-framework` | `chromium/8158` (`99da130a26ad610843d041a509efd8ea68cc05b7`) + Chromium build/dragonbox/fast_float via `scripts/fetch-pdfium.sh` | Git revision + pinned SHAs |
| Zig + `libghostty-vt` | `terminal` | Zig `0.17.1`, `libghostty-vt` `1.0.1` | Publisher minisign keys + tar path validation |
| `lzfse` | `filemanager` (`mountd`) | `lzfse-1.0` (`https://github.com/lzfse/lzfse/archive/refs/tags/lzfse-1.0.tar.gz`) | SHA-256 `cf85f373f09e9177c0b21dbfbb427efaedc02d035d2aade65eb58a3cbf9ad267` + tar path validation (skipped if AUR `lzfse` already installed) |

## 3. Verified Arch / CachyOS Compatibility Notes

- **CPU ISA (ASUS BR1100CKA / Celeron N4500):** `/lib/ld-linux-x86-64.so.2 --help` reports `x86-64-v2 (supported, searched)`; `x86-64-v3` and `x86-64-v4` are **not** supported. Do not enable `cachyos-v3`/`v4` repositories.
- **GPU (Intel Jasper Lake UHD Graphics):** `i915` kernel driver + Mesa 26.3.1 `iris` driver confirmed on `eglinfo -p gbm`: `EGL 1.5`, `OpenGL ES 3.2`. Note `eglinfo` uses `-p gbm` (not `--display gbm`).
- **`zlib` vs `zlib-ng-compat`:** CachyOS installs `zlib-ng-compat 2.3.3-2` (`[cachyos]`), which provides `zlib` and `libz.so=1-64` while conflicting with `core/zlib`. `packages.sh` detects `pacman -T zlib` and skips explicit `core/zlib` installation when a provider is already present.
- **`xkbcommon`:** Arch package name is `libxkbcommon` (`extra`), providing `xkbcommon.pc`.
- **`qtpaths6`:** Installed by `qt6-base` at `/usr/lib/qt6/bin/qtpaths6` (not `/usr/bin`). `build.sh` and `packages.sh` prepend `/usr/lib/qt6/bin` to `PATH`.
- **PAM Integration:**
  - `cutefish-compositor` detects `/etc/pam.d/system-auth` (without `common-auth`) and automatically installs `cutefish-auth-fedora` and `cutefish-auth-fingerprint-fedora`, which use `system-auth`.
  - `cutefish-dm` upstream only shipped Debian `@include common-auth` PAM stacks; `installer/patches/cutefish-dm/0001-arch-pam-system-auth.patch` adds equivalent `system-auth` / `system-login` detection for Arch/CachyOS.
- **`cutefish-core` `applicationsfolder`:** Upstream `ApplicationsFolderService` defaults `group = "sudo"` for `/Applications` bundle publishing. On Arch/CachyOS, the administrator group is `wheel` (`sudo` group does not exist unless created); this affects only optional `.app` bundle installation into `/Applications` at runtime and does not block desktop startup or normal applications.
- **Separate Native Applications:** `text-editor` (`cutefish-text-editor` + `cutefish-text-editor.desktop`) and `system-monitor` (`cutefish-system-monitor` + `cutefish-system-monitor.desktop`) remain completely separate repositories, builds, manifests, binaries, and desktop entries.
