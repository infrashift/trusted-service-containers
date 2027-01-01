---
x-okfw-id: "01a2cd13-a8c3-72dc-a76b-c3e6487c0f5b"
title: "omni-tuf-signer"
type: "image"
tags:
  - "image"
  - "omni-tuf-registry"
  - "build"
  - "first-party"
  - "private-source"
x-okfw-created: "2026-12-31T11:09:07-06:00"
x-okfw-timestamp: "2026-12-31T11:09:07-06:00"
description: "The TUF signer of the Omni TUF Registry, alone in its image, built first-party from a private pinned commit onto ubi9-micro."
---

# omni-tuf-signer

omni-tuf-signer is the only service that can use the online TUF keys of the registry. The keys stay in OpenBao Transit. The signer checks the votes of the builders before it signs.

## Track

Build track, enforcement `observe` (2026-12-31). See [Build track](/architecture/build-track--01a18382f2d2.md). First-party with a private source ([ADR-008](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md), [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md)). The source stays private, and the image is public. Trust class `internal`.

## Binaries

| Path | What it is |
|---|---|
| `/usr/bin/omni-tuf-signer` | The signer. It is the entrypoint. |

## Runtime

* Ports: 18093 (the API), 18094 (status). Each one listens on loopback by default.
* User: 1001 (`omnituf`), group 0.
* The journal needs a volume.

## Smoke tests and scan on 2026-12-31

We built the pin `611a9b31` for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. The source came from a local clone. We did not push the image. This does not show that CI can fetch the source.

1. The build ran `go mod verify`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(omnituf) gid=0(root)`, and `/usr/bin` has the 1 binary of the table.
3. `go version -m` shows go1.27.5, `vcs.revision=611a9b31…` and `vcs.modified=false`.
4. `grype --fail-on critical` and `grype --only-fixed --fail-on high` passed. The findings: 17 Medium, 15 Low, 1 Unknown. 1 of them is in a Go module. We used the grype database built on 2026-12-31.
5. We copied the signer out of the image and ran the acceptance tests of the registry with it. All 84 cases passed.

## Related

* [Images overview](/images/images-overview--01a1837da526.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
