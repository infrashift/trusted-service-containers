---
x-okfw-id: "01a2cd13-a902-71d1-a725-029ba316e1d2"
title: "sshadowforge-build-agent"
type: "image"
tags:
  - "image"
  - "sshadowforge"
  - "build"
  - "first-party"
  - "private-source"
x-okfw-created: "2026-12-31T11:09:07-06:00"
x-okfw-timestamp: "2026-12-31T11:09:07-06:00"
description: "The build agent of SSHadowForge with cuix, built first-party from a private pinned commit onto ubi9-micro."
---

# sshadowforge-build-agent

sshadowforge-build-agent takes a job, gives the build to cuixd of its host, and sends the result. A release builder also votes for the files and publishes them. The builder that publishes also yanks a withdrawn release in omni-tuf-registry. The CI builder can build each release a third time and compare its files with the records of the release builders. It has no vote. cuixd starts the microVMs. It is a program of the host, and this image does not have it.

## Track

Build track, enforcement `observe` (2026-12-31). See [Build track](/architecture/build-track--01a18382f2d2.md). First-party with a private source ([ADR-008](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md), [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md)). The source stays private, and the image is public. Trust class `internal`. The programs of cuix come from `tools/cuix`, the Go module in the forge that pins cuix. `goModuleDirs` in `versions.json` tells the private fetch to read it. So the image has one source.

## Binaries

| Path | What it is |
|---|---|
| `/usr/bin/sfd-build-agent` | The agent. It is the entrypoint. |
| `/usr/bin/sfd-probe` | The health check. |
| `/usr/bin/cuix` | Packs the output of a build and makes a vote. |

## Runtime

* Port: 8080 (`/healthz`).
* User: 1001 (`sfd`), group 0. The job of the forge runs it as UID 1501, because the relay to cuixd on the host has that ID.

## Smoke tests and scan on 2026-12-31

We built the pin `37ab2b9c` for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. The source came from a local clone. We did not push the image. This does not show that CI can fetch the source.

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(sfd) gid=0(root)`, and `/usr/bin` has the 3 binaries of the table.
3. `go version -m` shows go1.27.5, `vcs.revision=37ab2b9c…` and `vcs.modified=false`, `github.com/infrashift/cuix` v0.0.0-20261231163829-23af09115b5b.
4. `grype --fail-on critical` and `grype --only-fixed --fail-on high` passed. The findings: 17 Medium, 15 Low. None of them are in a Go module. We used the grype database built on 2026-12-31.

## Related

* [Images overview](/images/images-overview--01a1837da526.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
