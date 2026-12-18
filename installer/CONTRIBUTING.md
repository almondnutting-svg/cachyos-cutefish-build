# Contributing and maintenance

## Source of truth

Component selection, requirements, package modules, build order and terminal bootstrap are derived from the current official Cutefish documentation:

- https://cutefish.org/docs/building/
- https://cutefish.org/docs/architecture/
- https://github.com/cutefishos

Do not copy old Qt 5, abandoned AUR, or older SDDM packaging recipes into this project. Cutefish is its own Wayland compositor; `cutefish-dm` is a separate optional display-manager activation step.

## Updating upstream

Run `./scripts/update.sh`. It verifies official origins, fast-forwards the workspace and selected component checkouts only, rewrites the source lock and rebuilds changed components. It intentionally refuses divergent/non-fast-forward source histories. Check upstream dependency/module requirements and the exact component build order before changing manifests.

## Compatibility patches

Put reviewed patches at `patches/<upstream-repository>/<name>.patch`. Patches are checked with `git apply --check`, applied before build, and included in component fingerprints. A patch that no longer applies is a hard failure. No speculative patches are shipped.

## Before submitting changes

```bash
./tests/test-static.sh
./tests/test-integration.sh
shellcheck -x -S warning ../scripts/00-prepare-cachyos.sh install.sh doctor.sh rollback.sh uninstall.sh recover.sh scripts/*.sh scripts/lib/*.sh tests/*.sh
```

Changes to staging, uninstallation, display-manager or recovery logic need targeted mocked tests and a manual CachyOS test in a disposable VM or system with a DRM/KMS-capable virtual GPU. Test successful login and rollback from a TTY. A syntax test is not proof of PAM/GPU/desktop functionality.
