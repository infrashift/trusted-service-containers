---
id: "01a22338-ac40-77c5-8bcf-4c1f9219edf5"
title: "ADR-013: A build entry can install runtime packages from UBI"
type: "decision"
tags:
  - "decision"
  - "build"
  - "runtime-packages"
  - "soft-serve"
created: "2026-11-28T11:34:06-06:00"
timestamp: "2026-11-28T11:34:06-06:00"
description: "Proposed: a Go build entry that runs an external tool declares build.runtimePackages and installs them on ubi9-minimal from the signed UBI repositories; soft-serve needs git."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T11:34:06-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/lint-containerfiles.sh"
sources:
  - resource: "https://github.com/charmbracelet/soft-serve/blob/52ba4c852667ff464675b0876fcb1ca2da257dce/pkg/git/service.go"
    title: "soft-serve pkg/git/service.go at v0.12.4"
  - resource: "https://github.com/charmbracelet/soft-serve/blob/52ba4c852667ff464675b0876fcb1ca2da257dce/Dockerfile"
    title: "soft-serve Dockerfile at v0.12.4"
---

# ADR-013: A build entry can install runtime packages from UBI

A Go build entry that runs an external program declares the RPM names in `build.runtimePackages`. Its runtime stage installs them on `ubi9-minimal` from the Red Hat signed UBI repositories. The first entry is [soft-serve](/images/soft-serve--01a22338ac53.md), which runs `git`.

**Status:** Proposed, 2026-11-28, in the pull request that adds `soft-serve`. `@infrashift/security-admins` accept or reject it in that review.

## Context

The build track compiles a static Go binary onto `ubi9-micro`. `ubi9-micro` has `bash` and coreutils, but no package manager. See [Build track](/architecture/build-track--01a18382f2d2.md).

Soft Serve is a static Go binary, but it is not self-contained:

* `pkg/git/service.go` starts `git` for `upload-pack`, `receive-pack` and `upload-archive`. Without `git`, no clone and no push works.
* Soft Serve writes a hook into each repository. Each hook is a `#!/usr/bin/env bash` script.
* The vendor image is Alpine. Its Dockerfile installs `git`, `bash` and `openssh` with `apk`.

On 2026-11-28, `git-core` 2.52.0 was in the UBI 9 repositories. The `tzdata` RPM in `ubi9-minimal` ships no `/usr/share/zoneinfo`.

## The options

| Option | What it is | Result |
|---|---|---|
| A. `ubi9-micro` with no `git` | The build track as it is | Soft Serve starts, but each clone and each push fails. |
| B. Copy `git` from another stage | Copy the `git` binaries and their libraries into `ubi9-micro` | No RPM database records them. The scanners do not see them. Each library is a manual pin. |
| C. The kind `native` | ADR-010 | ADR-010 excludes Go: "The static-Go rules of the build track do not change." |
| D. `build.runtimePackages` | A build entry on `ubi9-minimal` installs named RPMs from the signed UBI repositories | The RPM database and the SBOM record each package. A rebuild clears a UBI finding. |

## Decision

Option D.

1. A build entry can declare `build.runtimePackages`, a list of RPM names. The schema holds each name to the RPM name grammar.
2. The base of such an entry must be `ubi9-minimal`. `scripts/lint-containerfiles.sh` and `scripts/build-leg.sh` both refuse another base.
3. `scripts/build-leg.sh` passes the names to the build as `RUNTIME_PACKAGES`.
4. The runtime stage upgrades the base from the signed UBI repositories. Then it runs exactly one install, of `${RUNTIME_PACKAGES}` and no other name.
5. The lint rejects each signature bypass, each new or enabled repository, an `rpm -i` of a file, and a compiler or a `-devel` package in the list.
6. A build entry without `build.runtimePackages` installs no package. The lint rejects a package install in its runtime stage. This rule also holds the 14 `ubi9-micro` build entries.
7. The rest of the build track does not change: the toolchain stage, the `certs` stage, the vendor cross-check, the five labels, UID 1001 in group 0, and `USER 1001` last.

UBI packages are not pinned by NEVRA, as on the kinds `package` and `native`. The SBOM records each package and its version.

## Consequences

* The image of such an entry is larger. `git-core` and its dependencies add 20 RPMs to `ubi9-minimal`.
* We own the findings of the UBI packages in the image. A rebuild on a current base clears most of them.
* `scripts/build-leg.sh` and `scripts/lint-containerfiles.sh` change, so the change rebuilds every leg once.
* The policy (`.github/pdp/policies.rego`) does not change. The review re-reads the base digest and the labels as for every build entry.

## Analysis

The `certs` stage of such an entry copies the `ubi9-minimal` bundle onto `ubi9-minimal`. The copy is byte-identical to the bundle of the base. We keep the stage, so that every build entry has one shape. A later change can remove it for a `ubi9-minimal` base.

## Related

* [soft-serve](/images/soft-serve--01a22338ac53.md)
* [Build track](/architecture/build-track--01a18382f2d2.md)
* [ADR-010: Valkey and LiteLLM build on UBI as the kind native](/decisions/adr-010-valkey-and-litellm-build-on-ubi-as-the-kind-native--01a1dee688b9.md)
* [ADR-009: A package build installs signed RPMs at pinned NEVRAs](/decisions/adr-009-a-package-build-installs-signed-rpms-at-pinned-nevras--01a1dd2247a6.md)
* [Decisions overview](/decisions/decisions-overview--01a1837da541.md)
