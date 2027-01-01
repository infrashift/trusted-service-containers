---
x-okfw-id: "01a1f9e9-4eac-721e-8c62-0ba25f8f6dfd"
title: "The agentic-iam-controlplane source repository is private"
type: "issue"
x-okfw-kind: "issue"
tags:
  - "issue"
  - "open"
  - "agentic-iam-controlplane"
  - "pipeline"
x-okfw-created: "2026-11-20T11:02:59-06:00"
x-okfw-timestamp: "2026-11-20T11:02:59-06:00"
description: "The source of the agentic-iam-controlplane entry is a private repository, so the anonymous fetch of CI fails and a build would publish its binaries to public GHCR."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-20T11:02:59-06:00"
---

# The agentic-iam-controlplane source repository is private

## Problem

`github.com/infrashift/agentic-iam-controlplane` is a private repository. This repository is public, and its pipeline assumes a public source:

* `scripts/fetch-source.sh` fetches the pinned commit over anonymous HTTPS. The build job has no token for a private repository, so the fetch fails.
* The pipeline pushes each image to GHCR, and the packages of this repository are public. A build that did fetch the source would publish the binaries of a private repository.

Thus the [agentic-iam-controlplane](/images/agentic-iam-controlplane--01a1f9e962c2.md) entry cannot build in CI while the source stays private.

## Context

On 2026-11-20, `gh repo view` reported the visibility `PRIVATE` for the source and `PUBLIC` for this repository. The GHCR package of [chit](/images/chit--01a1dbd53dc3.md) has the visibility `public`. Chit and [keto-cue](/images/keto-cue--01a1dbce4e47.md) are public repositories, so their builds do not have this problem.

The local build of 2026-11-20 used the git credentials of the operator. It does not show that CI can fetch the source.

## Options

1. The owner makes the source repository public. Then the entry builds as Chit does, with no pipeline change.
2. The pipeline gets a read token for private infrashift sources, and the image goes to a private package. That is a change to the pipeline and to the trust model. It needs its own reviewed pull request and a decision record.

## Status

Decided on 2026-11-28: option 2 for the fetch, without the private package. [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md) adds the private source path, and the entry sets `private: true`. The same day the owner amended the decision to "private repos, public images": the source stays private, and the image is published to the public namespaces with its public evidence, as every other image. The owner accepts that the binaries and the SBOM are public.

The issue stays open until the first CI build of the entry passes. That needs the secret `PRIVATE_SOURCE_READ_TOKEN`, which was set on `Build-Actor` on 2026-11-29T00:00:14Z. See [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md).

## Related

* [Add an upstream image](/operations/add-an-upstream-image--01a18383d9be.md)
* [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md)
