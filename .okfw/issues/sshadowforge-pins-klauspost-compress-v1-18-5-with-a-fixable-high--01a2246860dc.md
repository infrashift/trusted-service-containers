---
id: "01a22468-60dc-7a18-81c7-ab3b28daf31d"
title: "SSHadowForge pins klauspost/compress v1.18.5 with a fixable High"
type: "issue"
kind: "issue"
tags:
  - "issue"
  - "open"
  - "sshadowforge"
  - "cve"
created: "2026-11-28T17:10:00-06:00"
timestamp: "2026-11-28T17:10:00-06:00"
description: "The go.mod of SSHadowForge 883c3c75 requires github.com/klauspost/compress v1.18.5, which grype reports with GO-2026-6865 and GHSA-259r-337f-4rfw, so both SSHadowForge images go to quarantine-private/."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T17:10:00-06:00"
---

# SSHadowForge pins klauspost/compress v1.18.5 with a fixable High

## Problem

The `go.mod` of SSHadowForge at `883c3c75` requires `github.com/klauspost/compress` v1.18.5 (indirect). On 2026-11-28, grype (database built that day) reported two High findings with a fix in that module, in both [sshadowforge](/images/sshadowforge--01a2246860da.md) and [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md):

* GO-2026-6865, fixed in 1.20.2.
* GHSA-259r-337f-4rfw, fixed in 1.18.7.

A fixable High is blocking. Both entries are in `observe`, so the images go to `quarantine-private/`, not `trusted-private/`.

## Context

This repository cannot move a dependency of the source. The fix is a change in SSHadowForge: move `github.com/klauspost/compress` to v1.20.2 or later (for example `go get github.com/klauspost/compress@v1.20.2` and `go mod tidy`), then bump `sources.sshadowforge` to that commit.

## Status

Open. Waits for a change in SSHadowForge.

## Related

* [sshadowforge](/images/sshadowforge--01a2246860da.md)
* [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md)
* [CVE gate](/supply-chain/cve-gate--01a18383d875.md)
