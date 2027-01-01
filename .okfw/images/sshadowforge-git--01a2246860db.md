---
x-okfw-id: "01a22468-60db-7144-a2de-61517cd17e3e"
title: "sshadowforge-git"
type: "image"
tags:
  - "image"
  - "sshadowforge"
  - "build"
  - "first-party"
  - "private-source"
x-okfw-created: "2026-11-28T17:10:00-06:00"
x-okfw-timestamp: "2026-12-27T14:54:43-06:00"
description: "The git image of SSHadowForge: sfd-gitd, sfd-dispatcher, the two hooks and the probe with git-core and openssh-clients, built first-party from a private pinned commit onto ubi9-minimal."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-29T08:00:00-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/versions.json"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/Containerfiles/sshadowforge-git.Containerfile"
    title: "sshadowforge-git.Containerfile"
  - resource: "https://github.com/infrashift/sshadowforge/blob/34000258f2242b0a1d1165cb619f724f99357ba6/Containerfile"
    title: "sshadowforge Containerfile"
---

# sshadowforge-git

sshadowforge-git is the git image of SSHadowForge. It has the git daemon, the dispatcher, the two hooks, the probe and the job reader, and the RPMs `git-core` and `openssh-clients`. It uses the same source pin and the same private source path as [sshadowforge](/images/sshadowforge--01a2246860da.md). Only the fetch needs the read-only token. The image goes to the public `development/`, `quarantine/` and `trusted/` with its public evidence. A `versions.json` entry is one image, so the two images are two entries.

## Base and RPMs

The base is our `ubi9-minimal`, because git and ssh come as RPMs and `ubi9-micro` has no package manager. The entry lists them in `build.runtimePackages`. `scripts/build-leg.sh` passes them as `RUNTIME_PACKAGES`, and `scripts/lint-containerfiles.sh` requires that the runtime stage installs exactly `${RUNTIME_PACKAGES}`, with no signature bypass, on a `ubi9-minimal` base. This is the first build image with RPMs. The packages come by name from the signed UBI repositories, as `native.runtimePackages` do. UBI content is not pinned by NEVRA ([ADR-009](/decisions/adr-009-a-package-build-installs-signed-rpms-at-pinned-nevras--01a1dd2247a6.md)).

The runtime stage runs `microdnf upgrade` first, as the native images do. On 2026-11-28 the pinned base had `krb5-libs` el9_8 with 14 fixable Highs. UBI had published el9_9.2, and the upgrade cleared them. The image writes the installed NEVRAs to `/etc/sfd-packages.lock`, as the forge's image does.

## Binaries

| Path | What it is |
|---|---|
| `/usr/bin/sfd-gitd` | The git daemon. It is the entrypoint. |
| `/usr/bin/sfd-dispatcher` | Runs git for the build activities. |
| `/usr/bin/sfd-gatekeeper` | The pre-receive hook. `sfd-gitd` runs it from this path by default. |
| `/usr/bin/sfd-branch-update` | The post-receive hook. `sfd-gitd` runs it from this path by default. |
| `/usr/bin/sfd-probe` | The health check. |
| `/usr/bin/sfd-jobs` | Reads one job of a pool from the job queue. An operator uses it to read a job that waits. |

## Differences from the forge's own image

* ENTRYPOINT is `sfd-gitd`. The dispatcher service must set `entrypoint:` to use this image.
* `/var/lib/sfd-gitd` has the mode 0770, not 0750: `chmod g=u` lets an arbitrary UID in group 0 write it, as in every image here.
* The image adds tzdata and the CA bundle of the donor, as every build image here.

## Runtime

* Ports: 23231 (`SFD_GITD_ADDR`), 8080 (`HTTP_ADDR`, `/healthz`), 9464 (`METRICS_ADDR`).
* User: 1001 (`sfd`), group 0, `HOME=/tmp`, as the forge's image. `/var/lib/sfd-gitd/repos` is owned by 1001:0. The forge's compose mounts a volume at `/var/lib/sfd-gitd`.
* 1001:0 owns `/run/sfd-door`, with the mode 0750, as in the forge's image. `sfd-gitd` listens there on the Unix socket of `sfd-door`. A new volume of the sockets that the forge mounts there gets this owner.

## Smoke tests and scan on 2026-12-31 (`37ab2b9c`)

We built the pin `37ab2b9c` for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. The source came from a local clone. We did not push the image. This does not show that CI can fetch the source.

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(sfd) gid=0(root)`, and `/usr/bin` has the 6 binaries of the table.
3. `go version -m` shows go1.27.5, `vcs.revision=37ab2b9c…` and `vcs.modified=false`, `github.com/infrashift/agentic-iam-controlplane` v0.6.1.
4. `grype --fail-on critical` and `grype --only-fixed --fail-on high` passed. The findings: 5 High, 124 Medium, 125 Low. None of them are in a Go module. We used the grype database built on 2026-12-31.
5. The forge's `stack-test` on Docker passed with the two local images in place of its pins.

## Smoke tests and scan on 2026-12-27 (`feb9f3c2`)

Local amd64 build of the pin `feb9f3c2`, as for [sshadowforge](/images/sshadowforge--01a2246860da.md):

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed.
2. `git --version` printed 2.52.1. The user is `uid=1001(sfd) gid=0(root)`. `/run/sfd-door` is `sfd:root` with the mode 0750. `/usr/bin` has the six binaries.
3. `go version -m` on `sfd-gitd` shows go1.27.5, `agentic-iam-controlplane v0.6.0`, `vcs.revision=feb9f3c2…` and `vcs.modified=false`.
4. grype found no vulnerability in a Go module, and no Critical. The findings are 4 Highs with no fix (3 in `krb5-libs`, 1 in `expat`), 109 Medium and 123 Low, all in the RPMs. We used the grype database built on 2026-12-27.
5. The forge's `stack-test` on rootless Podman passed (25 PASS) with the two local images in place of its pins.

## Smoke tests and scan on 2026-12-04 (`4b5f09b8`)

Local amd64 build of the pin `4b5f09b8`, as for [sshadowforge](/images/sshadowforge--01a2246860da.md):

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed. The new test of `sfd-jobs` stops it without `EVENT_BUS_SERVERS`.
2. `git --version` printed 2.52.1. The user is `uid=1001(sfd) gid=0(root)`. `/run/sfd-door` is `sfd:root` with the mode 0750. `/usr/bin` has the six binaries.
3. `grype --fail-on critical` passed. `grype --only-fixed --fail-on high` passed. grype found no vulnerability in a Go module. The findings are 3 Highs with no fix (`libzstd`, `expat`), 97 Medium and 103 Low, all in the RPMs. We used grype 0.115.0 with the database built on 2026-12-02.
4. The forge's `stack-test` on rootless Podman passed with the two local images in place of its pins.

## Smoke tests and scan on 2026-11-29

Local amd64 build of the pin `34000258`, as for [sshadowforge](/images/sshadowforge--01a2246860da.md):

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed.
2. `git --version` printed 2.52.0. The user is `uid=1001(sfd) gid=0(root)`, and the entrypoint is `sfd-gitd`.
3. `go version -m` on `sfd-gitd` shows go1.27.4, the module `v0.0.0-20261129083438-34000258f224`, `agentic-iam-controlplane v0.1.1`, `vcs.revision=34000258…` and `vcs.modified=false`.
4. `grype --fail-on critical` passed. `grype --only-fixed --fail-on high` passed. grype found no vulnerability in a Go module. The findings are 10 Highs with no fix, 106 Medium and 99 Low, all in the RPMs, as on `cbaab9ae`. We used grype 0.115.0 with the database built on 2026-11-28.

## Smoke tests and scan on 2026-11-28 (`cbaab9ae`)

Local amd64 build of the pin `cbaab9ae`, as for [sshadowforge](/images/sshadowforge--01a2246860da.md):

1. `go mod verify` said "all modules verified" with `GOPROXY=off`.
2. `sfd-gitd` stopped with "no authorizer". `sfd-dispatcher` stopped without its auth seal keys. `sfd-probe` printed its usage, and in the image it exited 1 on a closed port. The hooks behaved as in sshadowforge.
3. `git --version` printed 2.52.0, and `ssh` is `/usr/bin/ssh`. The user is `uid=1001(sfd) gid=0(root)`. `/var/lib/sfd-gitd` and its `repos` directory have the mode 0770 and the owner `sfd:root`.
4. `go version -m` on `sfd-gitd` shows go1.27.4, the module `v0.0.0-20261128235408-cbaab9ae7ed6`, `agentic-iam-controlplane v0.1.0`, `vcs.revision=cbaab9ae…` and `vcs.modified=false`.
5. `grype --fail-on critical` passed. `grype --only-fixed --fail-on high` passed. grype found no vulnerability in a Go module.
6. The findings: 10 Highs with no fix (git-core, sqlite-libs, json-glib, libzstd, gpgme, expat), 106 Medium and 99 Low, all in the RPMs. No finding has a fix. We used grype 0.117.0 (the version in `tools.lock`) with the database built on 2026-11-28.
7. On the first pin, `883c3c75`, `grype --only-fixed --fail-on high` failed only on `github.com/klauspost/compress` v1.18.5, as in sshadowforge. See [SSHadowForge pins klauspost/compress v1.18.5 with a fixable High](/issues/sshadowforge-pins-klauspost-compress-v1-18-5-with-a-fixable-high--01a2246860dc.md).

## Related

* [sshadowforge](/images/sshadowforge--01a2246860da.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
* [Images overview](/images/images-overview--01a1837da526.md)
