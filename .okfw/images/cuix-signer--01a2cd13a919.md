---
x-okfw-id: "01a2cd13-a919-7a9d-abb6-d40b3709e9d2"
title: "cuix-signer"
type: "image"
tags:
  - "image"
  - "cuix"
  - "build"
  - "first-party"
  - "private-source"
x-okfw-created: "2026-12-31T11:09:07-06:00"
x-okfw-timestamp: "2026-12-31T11:09:07-06:00"
description: "The TUF signer of cuix as a service, built first-party from a private pinned commit onto ubi9-micro."
---

# cuix-signer

cuix-signer signs the snapshot and the timestamp of the TUF repositories of cuix. The keys stay in OpenBao Transit. The image does not have the PKCS#11 helper.

## Track

Build track, enforcement `observe` (2026-12-31). See [Build track](/architecture/build-track--01a18382f2d2.md). First-party with a private source ([ADR-008](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md), [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md)). The source stays private, and the image is public. Trust class `internal`.

## Binaries

| Path | What it is |
|---|---|
| `/usr/bin/cuix-signer` | The signer. It is the entrypoint. Use `serve -service FILE`. |

## Runtime

* Ports: 8443 (the API with mutual TLS), 8080 (`/healthz` and the API for a proxy on loopback). The configuration sets them.
* User: 1001 (`cuix`), group 0.
* The journal needs a volume.

## Smoke tests and scan on 2026-12-31

We built the pin `23af0911` for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. The source came from a local clone. We did not push the image. This does not show that CI can fetch the source.

1. The build ran `go mod verify`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(cuix) gid=0(root)`, and `/usr/bin` has the 1 binary of the table.
3. `go version -m` shows go1.27.5, `vcs.revision=23af0911…` and `vcs.modified=false`, `github.com/infrashift/cuix` v0.0.0-20261231163829-23af09115b5b.
4. `grype --fail-on critical` and `grype --only-fixed --fail-on high` passed. The findings: 17 Medium, 15 Low. None of them are in a Go module. We used the grype database built on 2026-12-31.

## Related

* [Images overview](/images/images-overview--01a1837da526.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
