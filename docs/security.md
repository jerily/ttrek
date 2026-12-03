# Security

[Documentation](readme.md) · [Project overview](../readme.md)

## Surface

Registry metadata and package build instructions are external inputs. Installation
runs scripts from the configured registry with the invoking user's privileges.

## Protections

Self-update accepts HTTPS metadata and downloads, verifies the published checksum
and version, and replaces the executable only after validation. Registry sync
uses Git's fast-forward checks and rejects dirty or unrelated checkouts.

Resolution validates registry JSON, owns metadata strings, and handles HTTP errors.
C++ resolution exceptions are converted to Tcl errors. Preview skips installation
and telemetry; tests use disposable projects. Dependency builds use version-pinned
HTTPS downloads, and the solver uses a pinned release.

Set `TTREK_TELEMETRY=0` to disable machine ID loading/saving, environment
collection, telemetry events and the environment ID request header. Unset or
`1` retains the default policy: telemetry is only enabled for the implicit public
HTTP registry. `ttrek version` reports the effective status without collecting
or sending telemetry. Existing machine ID files are left in place.

Recipe download steps can pin the archive bytes with a SHA-256 digest.
Install, clone and generated scripts verify the upstream or mirror response before
publishing or extracting it. Only recipes from the public registry use its mirror.

## Pending

Registry authentication, signed package manifests, and resource limits remain pending. The existing range
and prerelease semantics are preserved rather than replaced with npm semantics.
Large-registry performance and non-Linux platform validation remain follow-up work.
