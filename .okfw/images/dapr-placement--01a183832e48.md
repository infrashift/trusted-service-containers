---
x-okfw-id: "01a18383-2e48-7a0b-a06d-c32338773834"
title: "dapr-placement"
type: "image"
tags:
  - "image"
  - "dapr-placement"
  - "dapr"
  - "build"
x-okfw-created: "2026-10-28T12:16:14-05:00"
x-okfw-timestamp: "2026-10-28T12:23:41-05:00"
description: "The Dapr placement service for actors, built from the pinned Dapr source onto ubi9-micro in lockstep with daprd and dapr-scheduler."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-10-28T12:23:41-05:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/versions.json"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/Containerfiles/dapr-placement.Containerfile"
    title: "dapr-placement.Containerfile"
---

# dapr-placement

dapr-placement is the Dapr placement service, which handles actor distribution. We build it from source onto `ubi9-micro`.

## Track

Build track. We compile `placement` from the pinned `sources.dapr` commit with `Containerfiles/dapr-placement.Containerfile`. Dapr publishes no UBI variant. See [Build track](/architecture/build-track--01a18382f2d2.md).

One Dapr source produces the three images [daprd](/images/daprd--01a183832e23.md), [dapr-placement](/images/dapr-placement--01a183832e48.md) and [dapr-scheduler](/images/dapr-scheduler--01a183832e6e.md). `sources.dapr.lockstep` keeps them on the same commit. The source track is the 1.18 minor line. The platform moved up from 1.14. Version 1.14 is outside the Dapr N-2 support window.

## Trust class

`internal`. We verify our `ubi9-micro` base against the release key of `infrashift/trusted-base-images`. See [Upstream trust classes](/architecture/upstream-trust-classes--01a18382f3fb.md).

The binary cross-check compares our binary with the binary in `docker.io/daprio/placement`, trust class `none`, tier `best-effort`. It pins per-platform tags. Thus the extraction never depends on the resolution of a manifest list at run time. See [ADR-004: Dual provenance is an observation, not a gate](/decisions/adr-004-dual-provenance-is-an-observation-not-a-gate--01a18382f4a6.md).

## Enforcement

See `versions.json` for the current value. On 2026-10-28 the value was `enforce`.

## Variants and platforms

One variant, `runtime`. Architectures: `amd64`, `arm64`. The upstream manifest list also has windows/amd64 and linux/arm/v7. We do not build them.

## Runtime

* Ports: 50005, 8201, 8080, 9090. These come from the documentation. Before you rely on them, verify them against the options in cmd/placement.
* Entrypoint: /usr/bin/placement, with a compatibility symlink /placement.
* User: 1001. The service is stateless.

## Notes

* The cross-check uses `daprio/placement`, the image with one binary. `daprio/dapr` holds all six control-plane binaries. It is the wrong source for the comparison.
* The smoke test is `--help`, not `--version`. The placement binary registers no `version` flag, so `--version` exits 2. `--help` exits 0. It still proves that the binary links, starts and parses flags.

## Issues and waivers

Open issues:

* [The go-jose advisory GHSA-mgcc-cww5-fp2q blocks six images until upstream releases a fix](/issues/the-go-jose-advisory-ghsa-mgcc-cww5-fp2q-blocks-six-images-until-upstream-releases-a-fix--01a1838a14d3.md)
* [The 2026-09-30 drift left libcurl, grpc and amqp091-go findings that no bump clears](/issues/the-2026-09-30-drift-left-libcurl-grpc-and-amqp091-go-findings-that-no-bump-clears--01a1838a135e.md)
* [Five waivers match no finding after the October rebuilds](/issues/five-waivers-match-no-finding-after-the-october-rebuilds--01a1838a17b7.md)
* [Eight build Containerfiles say that fetch-source.sh removes .git](/issues/eight-build-containerfiles-say-that-fetch-source-sh-removes-git--01a18395b4ba.md)

Resolved issues:

* [The go1.26 toolchain pin 1.26.6 put 8 stdlib findings into every Go build](/issues/the-go1-26-toolchain-pin-1-26-6-put-8-stdlib-findings-into-every-go-build--01a1838a13e9.md)
* [The ubi9-minimal base pins were behind the sibling repository on 2026-10-28](/issues/the-ubi9-minimal-base-pins-were-behind-the-sibling-repository-on-2026-10-28--01a1838a1487.md)
* [The ubi9-micro base pins were behind the sibling repository on 2026-10-14](/issues/the-ubi9-micro-base-pins-were-behind-the-sibling-repository-on-2026-10-14--01a1838a1439.md)
* [The 2026-09-30 drift proposal had wrong crosscheck pins and stale hashes](/issues/the-2026-09-30-drift-proposal-had-wrong-crosscheck-pins-and-stale-hashes--01a1838a12ff.md)

Waivers (see `.github/pdp/exceptions.yaml` for the entries):

* [Waivers EXC-2026-0009 to 0015 accept grpc findings in Ory and dapr until 2026-12-29](/findings/waivers-exc-2026-0009-to-0015-accept-grpc-findings-in-ory-and-dapr-until-2026-12-29--01a1838a6af1.md)
* [Six waivers accept go-jose GHSA-mgcc-cww5-fp2q until 2026-11-27](/findings/six-waivers-accept-go-jose-ghsa-mgcc-cww5-fp2q-until-2026-11-27--01a1838a6c08.md)

Measurements:

* [On 2026-10-28 every build leg was trusted and every mirror leg was quarantined](/findings/on-2026-10-28-every-build-leg-was-trusted-and-every-mirror-leg-was-quarantined--01a1838a6fc5.md)
* [dapr v1.18.9 cleared the grpc, x/net and amqp091-go findings on 2026-10-28](/findings/dapr-v1-18-9-cleared-the-grpc-x-net-and-amqp091-go-findings-on-2026-10-28--01a1838a6f77.md)

## Related

* [daprd](/images/daprd--01a183832e23.md)
* [dapr-scheduler](/images/dapr-scheduler--01a183832e6e.md)
* [Build track](/architecture/build-track--01a18382f2d2.md)
* [Images overview](/images/images-overview--01a1837da526.md)
* [Bump an upstream source within its track](/operations/bump-an-upstream-source-within-its-track--01a18383da54.md)
