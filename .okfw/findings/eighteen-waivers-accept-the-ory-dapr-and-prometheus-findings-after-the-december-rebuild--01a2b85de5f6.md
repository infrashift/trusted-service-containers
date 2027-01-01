---
x-okfw-id: "01a2b85d-e5f6-7680-82a3-59d9f22ab017"
title: "Eighteen waivers accept the Ory, dapr and prometheus findings after the December rebuild"
type: "finding"
tags:
  - "finding"
  - "waiver"
  - "cve"
  - "ory"
  - "dapr"
  - "prometheus"
x-okfw-created: "2026-12-27T10:38:11-06:00"
x-okfw-timestamp: "2026-12-28T20:14:48-06:00"
description: "EXC-2026-0044 to EXC-2026-0061 accept Go module findings: six for dapr and prometheus until 2027-01-26, and twelve for Ory until 2027-02-25."
x:
  waivers:
    - "EXC-2026-0044"
    - "EXC-2026-0045"
    - "EXC-2026-0046"
    - "EXC-2026-0047"
    - "EXC-2026-0048"
    - "EXC-2026-0049"
    - "EXC-2026-0050"
    - "EXC-2026-0051"
    - "EXC-2026-0052"
    - "EXC-2026-0053"
    - "EXC-2026-0054"
    - "EXC-2026-0055"
    - "EXC-2026-0056"
    - "EXC-2026-0057"
    - "EXC-2026-0058"
    - "EXC-2026-0061"
    - "EXC-2026-0059"
    - "EXC-2026-0060"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/.github/pdp/exceptions.yaml"
stale_after: "2027-01-26T00:00:00Z"
---

# Eighteen waivers accept the Ory, dapr and prometheus findings after the December rebuild

PR #80 rebuilt the images on a new `ubi9-micro` and new Go toolchains. Eighteen waivers accept the Go module findings that no pin in the track clears.

## Record

| Waivers | Images | Expiry | Ticket |
|---|---|---|---|
| `EXC-2026-0044`, `EXC-2026-0045`, `EXC-2026-0046`, `EXC-2026-0047`, `EXC-2026-0048`, `EXC-2026-0049`, `EXC-2026-0050`, `EXC-2026-0051`, `EXC-2026-0052`, `EXC-2026-0053`, `EXC-2026-0054`, `EXC-2026-0055` | hydra, kratos, keto, oathkeeper | 2027-02-25 | [No Ory release clears the Go dependency findings in the four Ory images](/issues/no-ory-release-clears-the-go-dependency-findings-in-the-four-ory-images--01a1838a1296.md) |
| `EXC-2026-0056`, `EXC-2026-0057`, `EXC-2026-0058`, `EXC-2026-0061` | daprd, dapr-placement, dapr-scheduler, prometheus | 2027-01-26 | [dapr and prometheus pin an x/net version with two IDNA and HTTP/2 findings](/issues/dapr-and-prometheus-pin-an-x-net-version-with-two-idna-and-http-2-findings--01a2b85de5ce.md) |
| `EXC-2026-0059` | dapr-scheduler | 2027-01-26 | [The etcd in dapr-scheduler serves a grpc-gateway v1 that has no fixed release](/issues/the-etcd-in-dapr-scheduler-serves-a-grpc-gateway-v1-that-has-no-fixed-release--01a2b85de5e2.md) |
| `EXC-2026-0060` | prometheus | 2027-01-26 | [daprd and prometheus carry brotli and compress findings until upstream releases a fix](/issues/daprd-and-prometheus-carry-brotli-and-compress-findings-until-upstream-releases-a-fix--01a1dce6a75b.md) |

* `EXC-2026-0060` is deleted on 2026-12-28. prometheus `v3.17.0` clears its finding.
* Issued 2026-12-27. Owner `@ryancraig`. The owner accepted the Ory risks on that date.
* `EXC-2026-0009` to `EXC-2026-0032` and `EXC-2026-0035` to `EXC-2026-0040` are deleted. The new waivers replace them, or they match no finding now. dapr `v1.18.12` cleared the go-jose, brotli and compress findings of the dapr images.

## Why the x/net waivers name the package

Some x/net advisories also apply to the Go standard library, for example `GO-2026-6612` (Critical). A waiver with `package: "*"` also accepts that finding in `stdlib`, and hides an old compiler. Thus each waiver for x/net names `golang.org/x/net`. The policy test `test_build_stdlib_finding_hints_at_the_toolchain` found this in a draft.

## What removes the need

1. An upstream release in the track with the fixed modules. Re-pin it, and delete the waiver.
2. At each expiry, decide again. Do not renew without a decision.
