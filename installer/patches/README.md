# Local compatibility patches

The installer supports optional, locally maintained patch files without
silently modifying upstream source. Put a patch at:

```text
patches/<upstream-repository-name>/<short-description>.patch
```

Patches are applied with `git apply` before the build. Existing application is
detected, and a patch that no longer applies causes a hard stop rather than a
best-effort/possibly corrupt source tree.

No speculative compatibility patches are shipped. The current official build
guide documents a supported source build and the project repositories are
changing frequently; carrying guessed patches would be less reliable than
failing with the actual compiler/CMake diagnostic.
