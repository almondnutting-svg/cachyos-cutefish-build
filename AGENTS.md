
# Project Engineering Rules

## Research
- Always verify current technical information.
- Prioritize official Arch Linux, CachyOS, and upstream documentation.
- Never rely on outdated instructions without verification.

## Engineering
- Investigate root causes.
- Avoid superficial fixes.
- Preserve existing user work.
- Review the entire affected subsystem before modifying it.
- Prefer maintainable and testable implementations.

## Hardware
- Target hardware has 4 GB RAM and two CPU cores.
- Default compilation parallelism to one job.
- Avoid unnecessary concurrent builds.

## Cutefish
- Cutefish DM is the intended display manager.
- System Monitor and Text Editor must remain separate applications.
- Verify real executable and desktop integration.

## Testing
- Run relevant tests after changes.
- Add regression tests for repaired defects.
- Never fabricate successful results.
- Distinguish mocked, isolated, and real integration tests.

## Previous defects
- Investigate transaction directory creation failure.
- Investigate privilege handling.
- Revalidate xkbcommon/libxkbcommon.
- Revalidate zlib/zlib-ng-compat.
- Reconcile installer CLI arguments.
- Audit mocked sudo behavior in tests.

## Reporting
- Maintain a progress log.
- Review Git diffs.
- Document unresolved issues.
- Do not claim unverified success.
