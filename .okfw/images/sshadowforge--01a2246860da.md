---
x-okfw-id: "01a22468-60da-72d1-a207-118b7bdfae1a"
title: "sshadowforge"
type: "image"
tags:
  - "image"
  - "sshadowforge"
  - "build"
  - "first-party"
  - "private-source"
x-okfw-created: "2026-11-28T17:10:00-06:00"
x-okfw-timestamp: "2026-12-27T14:54:43-06:00"
description: "The application image of SSHadowForge: the gateway, projector, oneshots, probe, keytool and the two hooks, built first-party from a private pinned commit onto ubi9-micro with go1.27."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-29T08:00:00-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/versions.json"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/Containerfiles/sshadowforge.Containerfile"
    title: "sshadowforge.Containerfile"
  - resource: "https://github.com/infrashift/sshadowforge/blob/34000258f2242b0a1d1165cb619f724f99357ba6/Containerfile"
    title: "sshadowforge Containerfile"
---

# sshadowforge

sshadowforge is the application image of SSHadowForge, the event-sourced Git forge of infrashift. We build it from our own pinned commit, and no vendor image of it exists. The git daemon and the dispatcher are in a second image, [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md).

## Track

Build track. We compile eleven binaries from the pinned `sources.sshadowforge` commit onto our `ubi9-micro` base, with `Containerfiles/sshadowforge.Containerfile`. See [Build track](/architecture/build-track--01a18382f2d2.md).

SSHadowForge publishes no release tags. So `sources.sshadowforge.ref` is the Go pseudo-version of the pinned commit, and the track admits only that shape. The pin is `feb9f3c2`, the merge of the forge's pull request #8 to `main` on 2026-12-27. It adds a loopback TCP listener with PROXY v2 to `sfd-gateway` and `sfd-gitd`. The binaries of the two images are the same as on the previous pin. Its `go.mod` requires `agentic-iam-controlplane` v0.6.0 and go 1.27.5. The previous pin was `4b5f09b8`, the head of the forge's pull request #1 on 2026-12-04. That pin added three commands of the forge's compose: `sfd-door` and `sfd-pw-bridge` in this image, and `sfd-jobs` in [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md). Its `go.mod` required `agentic-iam-controlplane` v0.1.1. The pin before it was `34000258`. It changed no Go source of the forge, and its `go.mod` moved the private module to v0.1.1. The first pin was `883c3c75`. Its `go.mod` required `github.com/klauspost/compress` v1.18.5, which had a fixable High. `cbaab9ae` moves that module to v1.20.4. See [SSHadowForge pins klauspost/compress v1.18.5 with a fixable High](/issues/sshadowforge-pins-klauspost-compress-v1-18-5-with-a-fixable-high--01a2246860dc.md).

## Private source

The source repository is private, and `go.mod` requires the private module `github.com/infrashift/agentic-iam-controlplane` v0.6.0. The source sets `private: true` and lists that module in `privateGoModules`. See [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md).

* The private fetch step fetches the commit and runs `go mod download` with the read-only token. The token must read both repositories.
* The build runs with `GOPROXY=off` from that module cache, after `go mod verify`.
* Only the fetch differs. The image goes to `development/`, `quarantine/` and `trusted/`, with the same signatures, attestations and public evidence (SBOM, scan, provenance, the full review verdict) as every other image. The binaries and the SBOM are public; the source is not.

## Toolchain

`go.mod` asks for go 1.27.5, so the image uses the `go1.27` toolchain pin. See [Toolchain pins](/architecture/toolchain-pins--01a18382f31f.md).

## Trust class and provenance mode

`internal`. The entry declares `firstParty`, because infrashift is the only publisher. See [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md).

## One image for eleven binaries

| Path | What it is |
|---|---|
| `/usr/bin/sfd-gateway` | The HTTP and SSH front door. It is the entrypoint. |
| `/usr/bin/sfd-projector` | Projects the event log into the read model. |
| `/usr/bin/sfd-migrate` | The database migrations (a oneshot). |
| `/usr/bin/sfd-streams` | Creates the JetStream streams (a oneshot). |
| `/usr/bin/sfd-init` | Writes the TLS material of the stack (a oneshot). |
| `/usr/bin/sfd-probe` | The health check of each service. |
| `/usr/bin/sfd-keytool` | Converts SSH public keys and their hex traits. |
| `/usr/bin/sfd-gatekeeper` | The pre-receive hook. |
| `/usr/bin/sfd-branch-update` | The post-receive hook. |
| `/usr/bin/sfd-pw-bridge` | Sends each published release of the forge to package-watcher. |
| `/usr/bin/sfd-door` | The outer door of the gateway and of `sfd-gitd`. It runs on the host network and sends each connection to the Unix socket of the service in `/run/sfd-door`, with a PROXY v2 header. So the service sees the true address of the client. |

We do not build `sfd-forgery`. It publishes forged bus events for the stack test of the forge. A trusted image ships no tool that forges events. The forge's own package documentation says that its application image does not contain it, but its Containerfile ships it.

## Differences from the forge's own image

* ENTRYPOINT is `sfd-gateway`. The policy requires an entrypoint. The forge's compose starts each service with `command:` against an empty ENTRYPOINT, so each service other than the gateway must set `entrypoint:` to use this image.
* The forge's stack test runs `sfd-forgery` from the application image. With this image, the forge must build it separately.
* The image adds the passwd entry `sfd` (1001, group 0, home `/home/sfd`), tzdata and the CA symlinks, as every build image here.

## Runtime

* Ports: 8080 (`HTTP_ADDR` of each service, and `/healthz`), 9464 (`METRICS_ADDR`).
* User: 1001 (`sfd`), group 0. 1001:0 owns `/run/sfd-door`, with the mode 0750, as in the forge's image. The gateway listens there on the Unix socket of `sfd-door`.
* Build: `CGO_ENABLED=0`, `GOWORK=off`, `-trimpath`, `-s -w`, `GOTOOLCHAIN=local`, `GOPROXY=off`. No `-X`: the forge has no version variable (`noVersionSymbol`).

## Smoke tests and scan on 2026-12-31 (`6574061a`)

We built the pin `6574061a` for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. The source came from a local clone. We did not push the image. This does not show that CI can fetch the source.

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(sfd) gid=0(root)`, and `/usr/bin` has the 11 binaries of the table.
3. `go version -m` shows go1.27.5, `vcs.revision=6574061a…` and `vcs.modified=false`, `github.com/infrashift/agentic-iam-controlplane` v0.6.1.
4. `grype --fail-on critical` and `grype --only-fixed --fail-on high` passed. The findings: 17 Medium, 15 Low. None of them are in a Go module. We used the grype database built on 2026-12-31.
5. The forge's `stack-test` on Docker passed with this image and [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md) in place of its pins.

## Smoke tests and scan on 2026-12-27 (`feb9f3c2`)

We fetched the pin `feb9f3c2` from a local clone of the forge with `scripts/fetch-source.sh`. We downloaded the module cache with the Go credential of the operator. We built the image for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. We did not push it. This does not show that CI can fetch the source.

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed. The smoke tests did not change.
2. In the image, the user is `uid=1001(sfd) gid=0(root)`. `/run/sfd-door` is `sfd:root` with the mode 0750. `/usr/bin` has the eleven binaries.
3. `go version -m` on `sfd-gateway` shows go1.27.5, the module `v0.0.0-20261227204749-feb9f3c2edfe`, `agentic-iam-controlplane v0.6.0` with its `go.sum` hash, `golang.org/x/net` v0.64.0, `vcs.revision=feb9f3c2…` and `vcs.modified=false`.
4. grype found no vulnerability in a Go module, and no Critical or High. The findings are 15 Low and 17 Medium in the RPMs of the base. We used the grype database built on 2026-12-27.
5. The forge's `stack-test` on rootless Podman passed (25 PASS) with this image and [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md) in place of its pins, and with ACP v0.6.0.

## Smoke tests and scan on 2026-12-04 (`4b5f09b8`)

We fetched the pin `4b5f09b8` from GitHub with `scripts/fetch-private.sh` and the credential of the operator. We built the image for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. We did not push it. This does not show that CI can fetch the source.

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed. The two new tests stop `sfd-pw-bridge` without `SFD_PW_BRIDGE_ROOT` and `sfd-door` without routes. A copy of the Containerfile that expects another message of `sfd-door` failed the build, so the new test can fail.
2. In the image, the user is `uid=1001(sfd) gid=0(root)`. `/run/sfd-door` is `sfd:root` with the mode 0750. `/usr/bin` has the eleven binaries.
3. `go version -m` shows go1.27.4, the module `v0.0.0-20261205011816-4b5f09b8e156`, `agentic-iam-controlplane v0.1.1` with its `go.sum` hash, `github.com/klauspost/compress` v1.20.4, `vcs.revision=4b5f09b8…` and `vcs.modified=false`.
4. `grype --fail-on critical` passed. `grype --only-fixed --fail-on high` passed. grype found no vulnerability in a Go module. The findings are 16 Low and 30 Medium in the RPMs of the base. We used grype 0.115.0 with the database built on 2026-12-02.
5. The forge's `stack-test` on rootless Podman passed with this image and [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md) in place of its pins. It checks `sfd-door`, the init process of each forge service and the pushes of `sfd-gitd`.

## Smoke tests and scan on 2026-11-29

We fetched the pin `34000258` from a local clone of the forge with `scripts/fetch-source.sh`. We downloaded the module cache with the Go credential of the operator. We built the image for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. We did not push it. This does not show that CI can fetch the source.

1. The build ran `go mod verify` with `GOPROXY=off`, and the smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(sfd) gid=0(root)`, and the entrypoint is `sfd-gateway`. `sfd-gateway` stopped without `EVENT_BUS_SERVERS`. `sfd-probe` exited 1 on a closed port.
3. `go version -m` on `sfd-gateway` shows go1.27.4, the module `v0.0.0-20261129083438-34000258f224`, the dependency `agentic-iam-controlplane v0.1.1` with its `go.sum` hash, `github.com/klauspost/compress` v1.20.4, `vcs.revision=34000258…` and `vcs.modified=false`.
4. `grype --fail-on critical` passed. `grype --only-fixed --fail-on high` passed. grype found no vulnerability in a Go module. The findings are 16 Low and 27 Medium in the RPMs of the base, as on `cbaab9ae`. We used grype 0.115.0 with the database built on 2026-11-28.

## Smoke tests and scan on 2026-11-28 (`cbaab9ae`)

We fetched the pin `cbaab9ae` with `scripts/fetch-private.sh` and the git credential of the operator. We built it for amd64 on the local machine, with the build arguments that `scripts/build-leg.sh` gives. We did not push it. This does not show that CI can fetch the source.

1. `go mod verify` said "all modules verified" with `GOPROXY=off`.
2. `sfd-gateway`, `sfd-projector` and `sfd-streams` stopped without `EVENT_BUS_SERVERS`. `sfd-migrate` stopped without `POSTGRES_DSN`. `sfd-init` wrote the secrets into an empty directory. `sfd-probe` and `sfd-keytool` printed their usage. `sfd-gatekeeper` accepted an empty push and refused an unknown flag with exit 2. `sfd-branch-update` without its settings exited 0.
3. In the image, the user is `uid=1001(sfd) gid=0(root)`. `sfd-probe` exited 1 on a closed port.
4. `go version -m` on `sfd-gateway` shows go1.27.4, the module `v0.0.0-20261128235408-cbaab9ae7ed6`, the dependency `agentic-iam-controlplane v0.1.0` with its `go.sum` hash, `github.com/klauspost/compress` v1.20.4, `vcs.revision=cbaab9ae…` and `vcs.modified=false`.
5. `grype --fail-on critical` passed. `grype --only-fixed --fail-on high` passed. grype found no vulnerability in a Go module.
6. The findings are 16 Low and 27 Medium, all in the RPMs of the base. UBI has a fix for 17 of them (`glibc` and `libgcc`). `ubi9-micro` has no package manager, thus only a new base pin clears them. We used grype 0.117.0 (the version in `tools.lock`) with the database built on 2026-11-28.
7. On the first pin, `883c3c75`, `grype --only-fixed --fail-on high` failed on `github.com/klauspost/compress` v1.18.5 (GO-2026-6865 and GHSA-259r-337f-4rfw). See [SSHadowForge pins klauspost/compress v1.18.5 with a fixable High](/issues/sshadowforge-pins-klauspost-compress-v1-18-5-with-a-fixable-high--01a2246860dc.md).

## Related

* [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md)
* [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
* [Images overview](/images/images-overview--01a1837da526.md)
