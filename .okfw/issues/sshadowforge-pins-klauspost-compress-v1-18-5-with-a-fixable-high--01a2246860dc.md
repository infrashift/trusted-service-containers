---
x-okfw-id: "01a22468-60dc-7a18-81c7-ab3b28daf31d"
title: "SSHadowForge pins klauspost/compress v1.18.5 with a fixable High"
type: "issue"
x-okfw-kind: "issue"
tags:
  - "issue"
  - "resolved"
  - "sshadowforge"
  - "cve"
x-okfw-created: "2026-11-28T17:10:00-06:00"
x-okfw-timestamp: "2026-11-28T17:10:00-06:00"
description: "The go.mod of SSHadowForge 883c3c75 required github.com/klauspost/compress v1.18.5, with the fixable Highs GO-2026-6865 and GHSA-259r-337f-4rfw; the re-pin to cbaab9ae (v1.20.4) resolved it."
status: "deprecated"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T17:10:00-06:00"
---

# SSHadowForge pins klauspost/compress v1.18.5 with a fixable High

## Problem

The `go.mod` of SSHadowForge at `883c3c75` requires `github.com/klauspost/compress` v1.18.5 (indirect). On 2026-11-28, grype (database built that day) reported two High findings with a fix in that module, in both [sshadowforge](/images/sshadowforge--01a2246860da.md) and [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md):

* GO-2026-6865, fixed in 1.20.2.
* GHSA-259r-337f-4rfw, fixed in 1.18.7.

A fixable High is blocking. Both entries are in `observe`, so the images would go to `quarantine/`, not `trusted/`.

## Context

This repository cannot move a dependency of the source. The fix is a change in SSHadowForge: move `github.com/klauspost/compress` to v1.20.2 or later (for example `go get github.com/klauspost/compress@v1.20.2` and `go mod tidy`), then bump `sources.sshadowforge` to that commit.

## Resolution

Resolved on 2026-11-28.

* SSHadowForge `cbaab9ae` moves `github.com/klauspost/compress` to v1.20.4, the newest release that is at least two weeks old (2026-11-09). That release has the fix of GO-2026-6865 and of GHSA-259r-337f-4rfw.
* govulncheck v1.9.0 on `cbaab9ae` found no vulnerability in a module.
* The pin of `sources.sshadowforge` moves to `cbaab9ae` in the same pull request.
* On the local amd64 build of `cbaab9ae`, `grype --only-fixed --fail-on high` passed for both images (grype 0.117.0, database built on 2026-11-28). `sfd-gateway` has `github.com/klauspost/compress` v1.20.4.

## Related

* [sshadowforge](/images/sshadowforge--01a2246860da.md)
* [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md)
* [CVE gate](/supply-chain/cve-gate--01a18383d875.md)
