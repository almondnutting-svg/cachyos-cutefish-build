# Local compatibility patches

The installer supports optional, locally maintained patch files without
silently modifying upstream source. Put a patch at:

```text
patches/<upstream-repository-name>/<short-description>.patch
```

Patches are applied with `git apply` before the build. Existing application is
detected, and a patch that no longer applies causes a hard stop rather than a
best-effort/possibly corrupt source tree.

## Shipped patches

- `patches/cutefish-dm/0001-arch-pam-system-auth.patch`: Upstream `cutefish-dm`
  currently ships Debian PAM stacks referencing `@include common-auth`, which
  does not exist on CachyOS/Arch Linux. Mirroring `cutefish-compositor`'s own
  `system-auth` detection, this patch installs Arch-compatible `cutefish-dm`
  and `cutefish-dm-greeter` PAM stacks using `system-login`, `pam_unix`,
  `pam_systemd`, and `/etc/locale.conf` when `/etc/pam.d/system-auth` exists
  and `/etc/pam.d/common-auth` does not.
