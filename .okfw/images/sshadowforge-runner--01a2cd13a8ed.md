---
x-okfw-id: "01a2cd13-a8ed-741b-90d0-39cf44e2de22"
title: "sshadowforge-runner"
type: "image"
tags:
  - "image"
  - "sshadowforge"
  - "build"
  - "first-party"
  - "private-source"
x-okfw-created: "2026-12-31T11:09:07-06:00"
x-okfw-timestamp: "2026-12-31T11:09:07-06:00"
description: "The build runner of SSHadowForge with cuix, cuix-repo, git and ssh, built first-party from a private pinned commit onto ubi9-minimal."
---

# sshadowforge-runner

sshadowforge-runner fetches a commit from the forge, packs it as a package of the build channel of cuix, and gives a job to the builders.

## Track

Build track, enforcement `observe` (2026-12-31). See [Build track](/architecture/build-track--01a18382f2d2.md). First-party with a private source ([ADR-008](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md), [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md)). The source stays private, and the image is public. Trust class `internal`. The programs of cuix come from `tools/cuix`, the Go module in the forge that pins cuix. `goModuleDirs` in `versions.json` tells the private fetch to read it. So the image has one source.

## Binaries

| Path | What it is |
|---|---|
| `/usr/bin/sfd-runner` | The runner. It is the entrypoint. |
| `/usr/bin/sfd-probe` | The health check. |
| `/usr/bin/cuix` | Evaluates and packs a package. |
| `/usr/bin/cuix-repo` | Publishes the build channel as a TUF repository. |

## Runtime

* Ports: 8443 (the build channel), 8080 (`/healthz`), 9464 (metrics).
* User: 1001 (`sfd`), group 0, `HOME=/tmp`.
* `/var/lib/sfd-runner` has the state. Mount a volume there.
* RPMs: `git-core` and `openssh-clients`, as in [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md).

## Smoke tests and scan on 2026-12-31

We built the pin `37ab2b9c` for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. The source came from a local clone. We did not push the image. This does not show that CI can fetch the source.

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(sfd) gid=0(root)`, and `/usr/bin` has the 4 binaries of the table.
3. `go version -m` shows go1.27.5, `vcs.revision=37ab2b9c…` and `vcs.modified=false`, `github.com/infrashift/cuix` v0.0.0-20261231163829-23af09115b5b.
4. `grype --fail-on critical` and `grype --only-fixed --fail-on high` passed. The findings: 5 High, 124 Medium, 125 Low. None of them are in a Go module. We used the grype database built on 2026-12-31.

## Related

* [Images overview](/images/images-overview--01a1837da526.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
