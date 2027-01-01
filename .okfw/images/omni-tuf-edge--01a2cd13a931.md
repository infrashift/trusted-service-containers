---
x-okfw-id: "01a2cd13-a931-7821-93e4-0f711c28cd10"
title: "omni-tuf-edge"
type: "image"
tags:
  - "image"
  - "omni-tuf-registry"
  - "caddy"
  - "build"
  - "first-party"
  - "private-source"
x-okfw-created: "2026-12-31T11:09:07-06:00"
x-okfw-timestamp: "2026-12-31T11:09:07-06:00"
description: "Caddy with no routes for the read edge of the Omni TUF Registry, built first-party from a private pinned commit onto ubi9-micro."
---

# omni-tuf-edge

omni-tuf-edge is the web server of the read edge. It is the standard Caddy with no plugin. The image has no routes. The job mounts them.

## Track

Build track, enforcement `observe` (2026-12-31). See [Build track](/architecture/build-track--01a18382f2d2.md). First-party with a private source ([ADR-008](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md), [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md)). The source stays private, and the image is public. Trust class `internal`. The registry pins Caddy in `tools/caddy`, a Go module of its own.

## Why not the tag of Caddy

On 2026-12-31 the newest release was v2.11.9. A build of its commit had four fixable High findings: `GO-2026-6860`, `GO-2026-7051` and `GO-2026-7052` in `golang.org/x/net`, and `GHSA-fpmh-frq8-7rj8` in `klauspost/compress`. The gate sends such an image to `quarantine/`. The module of the registry asks for later libraries, so no waiver is necessary. When a Caddy release has these libraries, the module can use it unchanged.

## Binaries

| Path | What it is |
|---|---|
| `/usr/bin/caddy` | Caddy. It is the entrypoint. |

## Runtime

* The configuration sets the port. 8080 is only an example.
* `caddy version` prints `unknown`, because nothing stamps the version. `go version -m` and the SBOM have it.
* User: 1001 (`omnituf`), group 0. The binary has no capability, so use a port above 1023.
* Caddy writes below `XDG_DATA_HOME` and `XDG_CONFIG_HOME`. Set the two to a directory that the user can write.

## Smoke tests and scan on 2026-12-31

We built the pin `611a9b31` for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. The source came from a local clone. We did not push the image. This does not show that CI can fetch the source.

1. The build ran `go mod verify`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(omnituf) gid=0(root)`, and `/usr/bin` has the 1 binary of the table.
3. `go version -m` shows go1.27.5, `github.com/caddyserver/caddy/v2` v2.11.9.
4. `grype --fail-on critical` and `grype --only-fixed --fail-on high` passed. The findings: 1 High, 19 Medium, 15 Low, 1 Unknown. 4 of them are in a Go module. We used the grype database built on 2026-12-31.
5. The High is `GHSA-mgcc-cww5-fp2q` in `go-jose/go-jose/v3` v3.0.5, and it has no fix in v3. Caddy uses this module for ACME and OIDC. The configuration of the read edge uses neither.
6. With no capability, no network and a read-only root, `caddy validate` accepted the two configuration files of the registry's job.

## Related

* [Images overview](/images/images-overview--01a1837da526.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
