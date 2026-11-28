---
id: "01a22340-9e23-769b-812d-70e37be72def"
title: "Soft Serve is archived upstream and v0.12.4 has a fixable High in golang.org/x/net"
type: "issue"
kind: "issue"
tags:
  - "issue"
  - "open"
  - "soft-serve"
  - "quarantine"
created: "2026-11-28T11:42:47-06:00"
timestamp: "2026-11-28T11:42:47-06:00"
status: "draft"
resource: "https://github.com/charmbracelet/soft-serve"
description: "Charm archived soft-serve on 2026-10-26 with no more security updates; v0.12.4 pins golang.org/x/net v0.60.0 (GO-2026-6860, fixed in 0.62.0), so both legs quarantine."
---

# Soft Serve is archived upstream and v0.12.4 has a fixable High in golang.org/x/net

## Problem

The [soft-serve](/images/soft-serve--01a22338ac53.md) image has one blocking finding, and no upstream release can clear it.

* On 2026-10-26, three days after v0.12.4, Charm added a sunset notice to the README and archived `charmbracelet/soft-serve`. The notice says: "No further security updates will be applied."
* v0.12.4 pins `golang.org/x/net` v0.60.0. GO-2026-6860 (High, a quadratic cost in `html.Parse`) has a fix in v0.62.0. A High with a fix blocks. See [CVE gate](/supply-chain/cve-gate--01a18383d875.md).
* `govulncheck -mode=binary` on our amd64 binary (2026-11-28) found `html.Parse` from GO-2026-6860, `html.Render` from GO-2026-6866 (Medium), and `openpgp/armor` from GO-2026-5932.

Thus the review of each leg will show **PASS (observe)** and the namespace `quarantine/`. The consumer, SSHadowForge, cannot pin an image from `trusted/`.

## Context

The local scan on 2026-11-28 (grype 0.115.0, DB built 2026-11-28T06:20Z, amd64): 0 Critical; 12 High, 1 with a fix; 109 Medium; 99 Low. The other 11 Highs have no fix: 3 in `git-core` 2.52.0, 3 in `sqlite-libs`, and 1 each in `json-glib`, `libzstd`, `gpgme`, `expat` and `go-jose/v3` v3.0.5.

## Options

1. Waive GO-2026-6860 with an expiry. Follow [Waive a CVE](/operations/waive-a-cve--01a18383da9f.md). A waiver only delays the problem, because no upstream fix will come.
2. Maintain a fork under `github.com/infrashift/` that bumps the Go dependencies, and pin the fork. The fork is then our code to keep current.
3. Change the build to raise a dependency (`go get golang.org/x/net@v0.62.0`) before the compile. That modifies the pinned source and needs its own decision.
4. Choose a Git server that has an active upstream.

## Acceptance criteria

- [ ] The owner chooses an option and records the decision.
- [ ] A review of the `soft-serve` legs shows zero blocking findings, or the pull request says why `quarantine/` is the intended result.

## Related

* [soft-serve](/images/soft-serve--01a22338ac53.md)
* [ADR-013: A build entry can install runtime packages from UBI](/decisions/adr-013-a-build-entry-can-install-runtime-packages-from-ubi--01a22338ac40.md)
* [Read the review comment before you merge an image PR](/operations/read-the-review-comment-before-you-merge-an-image-pr--01a18383daeb.md)
* [Issues overview](/issues/issues-overview--01a1837da5b0.md)
