---
x-okfw-id: "01a1dce6-a75b-717b-ba03-5f47df12279e"
title: "daprd and prometheus carry brotli and compress findings until upstream releases a fix"
type: "issue"
x-okfw-kind: "issue"
tags:
  - "issue"
  - "resolved"
  - "cve"
  - "waiver"
  - "dapr"
  - "prometheus"
x-okfw-created: "2026-11-14T19:51:06-06:00"
x-okfw-timestamp: "2026-12-28T20:14:48-06:00"
description: "dapr v1.18.12 and prometheus v3.17.0 have the fixed brotli and compress modules, so the waivers of daprd and prometheus are removed."
status: "deprecated"
---

# daprd and prometheus carry brotli and compress findings until upstream releases a fix

## Problem

On 2026-11-14, the reviews of PR #46 to PR #52 blocked two build images on Go module findings in their pinned upstream source:

| Image | Upstream pin | Finding | Package |
|---|---|---|---|
| daprd | dapr `v1.18.10` | `GO-2026-6888` (Critical) | `github.com/andybalholm/brotli` |
| daprd | dapr `v1.18.10` | `GO-2026-6865` (High) | `github.com/klauspost/compress` |
| prometheus | prometheus `v3.15.1` | `GO-2026-6865` (High) | `github.com/klauspost/compress` |

## Context

* On 2026-11-14, `v1.18.10` was the newest dapr release in its track, and `v3.15.1` was the newest prometheus release in its track. PR #52 pins dapr `v1.18.10`.
* We build upstream source without changes. Thus only an upstream release with the fixed modules clears the findings.
* Waivers `EXC-2026-0039` (daprd) and `EXC-2026-0040` (prometheus) accept the findings until 2026-12-14.
* On 2026-12-27, dapr `v1.18.12` cleared both findings on daprd (PR #80). prometheus has no newer release in its track, so `EXC-2026-0060` accepts `GHSA-fpmh-frq8-7rj8` (an alias of `GO-2026-6865`) until 2027-01-26. prometheus `v3.17.0` clears it, but that is a track change.

## Acceptance criteria

- [x] An upstream release clears the findings, and a re-pin removes the waivers. For prometheus, this was a track change.
- [x] Or, before 2026-12-14, a new review renews or removes the waivers.

## Resolution

Resolved on 2026-12-28.

* prometheus moves from `v3.15.1` to `v3.17.0`, which pins compress v1.20.5. The change deletes `EXC-2026-0060`.
* A scan of the local amd64 build with grype 0.117.0 (the version in `tools.lock`) shows no `klauspost/compress` finding. One finding blocks, `GO-2026-7051` in x/net, and `EXC-2026-0061` accepts it.
* A local test used the configuration and the alert rules of the consumer, for both of its datacenter types. `v3.17.0` read the data of `v3.15.1`, and `v3.15.1` read the data again after a rollback. The test used one node and test data.
