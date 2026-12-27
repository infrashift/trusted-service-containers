---
id: "01a2b85d-e5ce-7fee-988f-aed883c6af74"
title: "dapr and prometheus pin an x/net version with two IDNA and HTTP/2 findings"
type: "issue"
kind: "issue"
tags:
  - "issue"
  - "open"
  - "cve"
  - "waiver"
  - "dapr"
  - "prometheus"
created: "2026-12-27T10:38:11-06:00"
timestamp: "2026-12-27T10:38:11-06:00"
description: "On 2026-12-27, dapr v1.18.12 and prometheus v3.15.1 carried GO-2026-7051, and dapr also carried GO-2026-7052; no release in the track has x/net v0.64.0."
---

# dapr and prometheus pin an x/net version with two IDNA and HTTP/2 findings

## Problem

`golang.org/x/net` before v0.64.0 has two High findings. Both let a client use too much CPU time. No release in the track of dapr or prometheus has the fix.

| Image | Upstream pin | x/net | Findings that block | Call path (govulncheck, 2026-12-27) |
|---|---|---|---|---|
| daprd | dapr `v1.18.12` | v0.62.0 | `GO-2026-7051`, `GO-2026-7052` | Only to `GO-2026-7051` |
| dapr-placement | dapr `v1.18.12` | v0.62.0 | `GO-2026-7051` | None |
| dapr-scheduler | dapr `v1.18.12` | v0.62.0 | `GO-2026-7051`, `GO-2026-7052` | Only to `GO-2026-7051` |
| prometheus | prometheus `v3.15.1` | v0.60.0 | `GO-2026-7051` | To `GO-2026-7051` |

## Context

* We build upstream source without changes. Thus only an upstream release with the fixed module clears the findings.
* On 2026-12-27, dapr `master` had x/net v0.65.0 and prometheus `main` had v0.64.0. prometheus `v3.17.0`, the newest release, had v0.63.0.
* Waivers `EXC-2026-0056`, `EXC-2026-0057`, `EXC-2026-0058`, `EXC-2026-0061` accept the findings until 2027-01-26.

## Acceptance criteria

- [ ] An upstream release in the track clears the findings, and a re-pin removes the waivers.
- [ ] Or, before 2027-01-26, a new review renews or removes the waivers.
