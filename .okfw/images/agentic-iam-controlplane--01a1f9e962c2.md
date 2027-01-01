---
x-okfw-id: "01a1f9e9-62c2-7c18-9081-ed66b8412ffa"
title: "agentic-iam-controlplane"
type: "image"
tags:
  - "image"
  - "agentic-iam-controlplane"
  - "build"
  - "first-party"
x-okfw-created: "2026-11-20T11:03:04-06:00"
x-okfw-timestamp: "2026-12-29T11:46:30-06:00"
description: "The infrashift control plane for agent identity and access: control-plane, acp-deploy, ssh-bastion and acpctl, built first-party from a pinned infrashift commit onto ubi9-micro with the go1.27 toolchain."
status: "draft"
generated:
  by: "claude-code/opus-5-6"
  at: "2026-12-29T11:46:30-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/versions.json"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/Containerfiles/agentic-iam-controlplane.Containerfile"
    title: "agentic-iam-controlplane.Containerfile"
  - resource: "https://github.com/infrashift/agentic-iam-controlplane/blob/748ba408c7a41da4586d21d8a8afdadc14ef85a5/deploy/Containerfile"
    title: "agentic-iam-controlplane deploy/Containerfile"
---

# agentic-iam-controlplane

agentic-iam-controlplane is the infrashift control plane for agent identity and access. The image holds the server `control-plane`, the deploy tool `acp-deploy`, the reference bastion `ssh-bastion` and the operator CLI `acpctl`. We build it from our own pinned commit, and no vendor image of it exists.

## Track

Build track. We compile the four binaries from the pinned `sources.agentic-iam-controlplane` commit onto our `ubi9-micro` base, with `Containerfiles/agentic-iam-controlplane.Containerfile`. See [Build track](/architecture/build-track--01a18382f2d2.md).

The pin is the release tag `v0.6.1`. Its annotated tag object `4b18bcc5` points to the commit `748ba408`, the merge of pull request 23 of the control plane. When TSC publishes this image, SSHadowForge moves its `go.mod` to this version. The track admits the `v0.6` release line, and it did not change with this pin.

`v0.6.1` gives each task and sidecar of the OpenRonin render a memory maximum above its reservation (its ADR-0046). Without a maximum, OpenRonin uses the reservation as the limit of the container. Of the four binaries, only `acp-deploy` imports the changed package. The code of `control-plane`, `ssh-bastion` and `acpctl` did not change. `go.mod`, `go.sum` and the usage text of `acpctl` did not change.

The pin before was `v0.6.0` (commit `2a7e700f`, the merge of pull request 22). It added the native OpenRonin form of the deployment (ADR-0046). `acp-deploy` renders OpenRonin jobs, and a manifest of the secret files of each task.

The pin before `v0.6.0` was `v0.5.0` (commit `035d159e`, the merge of pull request 21). It added the sponsors of a declared Agent, the stop of a runner, client certificates for federated tokens and OpenBao PKI with a CRL check (ADR-0040 to ADR-0044, all in `v0.4.0`). It also added person delegations to a deputy (ADR-0045) and the SSH relay reply before the close of the channel (its ISSUE-037).

The pin before `v0.5.0` was `v0.3.0` (commit `beee7507`, the merge of pull request 16). It added the kube form of the deployment, the consumer overlay, second factors, the person SSH CA, `acpctl login` (all in `v0.2.0`), and the retirement of the static SSH keys of people, declared Agents and the signer of the agent CA (ADR-0037 to ADR-0039).

The pin before `v0.3.0` was `v0.1.1` (commit `076796bc`). It gave the test echo service its own image name in a render. The pin before that was `v0.1.0` (commit `4bc09dbf`). `v0.1.1` gives the test echo service its own image name in a render. Of the four binaries, only `acp-deploy` imports the changed package. The code of `control-plane`, `ssh-bastion` and `acpctl` did not change. The first candidate pin was `717a78a1`, the merge of pull request 6 of the control plane (its Podman Quadlet deployment, ISSUE-021 and ADR-0022). That candidate was never merged.

## Private source

The source repository is private. The entry sets `sources.agentic-iam-controlplane.private: true`, so the image uses the private source path of [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md):

* CI fetches the commit with the read-only token in the private fetch step. `go.mod` requires no private module, so the build downloads its public modules as the other Go images do.
* Only the fetch differs. The image goes to `development/`, `quarantine/` and `trusted/`, with the same signatures, attestations and public evidence (SBOM, scan, provenance, the full review verdict) as every other image. The binaries and the SBOM are public; the source is not. It is pulled anonymously.
* CI needs the secret of [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md). It was set on `Build-Actor` on 2026-11-29T00:00:14Z.
* `drift-upstream.sh` skips this source. A person bumps `commit` and `ref` together, in a reviewed pull request.

## Toolchain

The `go.mod` of the control plane asks for go 1.27.3. With `GOTOOLCHAIN=local`, go 1.26.11 refuses the build:

```
go: go.mod requires go >= 1.27.3 (running go 1.26.11; GOTOOLCHAIN=local)
```

Thus this image uses the `go1.27` toolchain pin. It is the first image on that pin. The other Go images stay on `go1.26`. See [Toolchain pins](/architecture/toolchain-pins--01a18382f31f.md).

## Trust class and provenance mode

`internal`. The upstream signature that we verify is the signature of our `ubi9-micro` base. See [Upstream trust classes](/architecture/upstream-trust-classes--01a18382f3fb.md).

The entry declares `firstParty`, because infrashift is the only publisher of the control plane. No binary cross-check runs. See [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md).

## Enforcement

See `versions.json` for the current value. On 2026-11-20 the value was `observe`.

## One image for four binaries

| Path | What it is |
|---|---|
| `/usr/bin/control-plane` | The server. It is the entrypoint. Ports 5680 (hooks), 5681 (the session API, mutual TLS) and 5682 (the console). Health is on 127.0.0.1:5683 in the container. |
| `/usr/bin/acp-deploy` | The oneshot `init-db` and `init` units of the Quadlet render. `acp-deploy probe` is the health check of each unit. |
| `/usr/bin/ssh-bastion` | The reference SSH bastion of ADR-0017 of the control plane. |
| `/usr/bin/acpctl` | The operator CLI. It calls the session API over mutual TLS. |

The binaries embed the database migrations, the catalog and the Quadlet templates. Thus the image needs no runtime file. We do not build `mcp-echo`, which is a test upstream. A trusted image ships no test fixture. From `v0.1.1`, a render with a test inventory names a separate `echo` image, and the consumer builds that image. So a test render can run this image for the control plane. Before `v0.1.1`, the echo container ran from the control plane image, and a test render could not run this image. We do not build `egress-ep` and `ssh-ep` either. These Enforcement points run beside the agents, not in the control plane deployment.

## Runtime

* Ports: 5680, 5681, 5682. The render of the control plane sets the addresses; these are its defaults.
* Command: `control-plane`. The server needs its settings, for example `ACP_API_ADDR`.
* User: 1001 (`acp`), group 0, home `/home/acp`, with tzdata. The Quadlet units run the image read-only with `User=1001`.
* Build: `CGO_ENABLED=0`, `GOWORK=off`, `-trimpath`, `-s -w`, `GOTOOLCHAIN=local`.
* The control plane has no version variable. The entry sets `noVersionSymbol` and an empty `ldflagsVars`, and the build passes no `-X`. The server reads the module version from the Go build info.

## Smoke tests and scan on 2026-12-29 (`v0.6.1`)

We fetched `v0.6.1` from a local clone of the control plane with `scripts/fetch-source.sh`. The script checked that the commit is the commit of the tag. We built the image for amd64 on the local machine. This does not show that CI can fetch the source.

1. The smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe http://127.0.0.1:1/` exited 1.
3. `acp-deploy images` with the test inventory `inventory.compose-test.json` listed `echo` as an image. With `inventory.example.json` and `inventory.ronin.json`, it did not list `echo`.
4. `go version -m` on the four binaries shows go1.27.5, the module version `v0.6.1`, `vcs.revision=748ba408…` and `vcs.modified=false`.
5. The scan has no Critical and no High finding (grype 0.115.0, database built 2026-12-29). It has 32 Low and Medium findings (15 Low, 17 Medium). The new pins of the `go1.27` toolchain and the base removed the 22 High findings of the `v0.6.0` scan.

## Smoke tests and scan on 2026-12-26 (`v0.6.0`)

We fetched `v0.6.0` from a local clone of the control plane with `scripts/fetch-source.sh`. The script checked that the commit is the commit of the tag. We built the image for amd64 on the local machine with the build arguments of `scripts/build-leg.sh`. This does not show that CI can fetch the source.

1. The smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe http://127.0.0.1:1/` exited 1.
3. `acp-deploy images` with the test inventory `inventory.compose-test.json` listed `echo` as an image. With `inventory.example.json` and `inventory.ronin.json`, it did not list `echo`.
4. `go version -m` on the four binaries shows go1.27.4, the module version `v0.6.0`, `vcs.revision=2a7e700f…` and `vcs.modified=false`.
5. The scan does not pass (grype 0.115.0, database built 2026-12-26). The image has no Critical and 22 High findings, and each High has a fix:
   * 16 are in the Go standard library of go1.27.4: GO-2026-7037, GO-2026-7038, GO-2026-7051 and GO-2026-7052, in each of the four binaries. go1.27.5 fixes them.
   * 6 are in the `glibc` RPMs of the `ubi9-micro` base: CVE-2026-136270 and CVE-2026-146838, in each of the three RPMs. `glibc-2.34-290.el9_9.3` fixes them.
6. The same source built with go1.27.5 has only the 6 `glibc` findings. Thus the pin of the control plane adds no finding. The `go1.27` toolchain and the base need new pins before the review can pass this image.

## Smoke tests and scan on 2026-12-10 (`v0.5.0`)

We fetched `v0.5.0` from a local clone of the control plane with `scripts/fetch-source.sh`. The script checked that the commit is the commit of the tag. We built the image for amd64 on the local machine with the build arguments of `scripts/build-leg.sh`. This does not show that CI can fetch the source.

1. The smoke tests of the builder stage passed, with the new usage text of `acpctl`.
2. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe http://127.0.0.1:1/` exited 1.
3. `acp-deploy images` with the test inventory `inventory.compose-test.json` listed `echo` as an image. With `inventory.example.json`, it did not list `echo`.
4. `go version -m` on the four binaries shows go1.27.4, the module version `v0.5.0`, `vcs.revision=035d159e…` and `vcs.modified=false`.
5. `grype --fail-on critical` and `grype --only-fixed --fail-on high` both passed (grype 0.115.0, database built 2026-12-10). The image has no Critical, no High and no Go module finding. The 46 Low and Medium findings (16 Low, 30 Medium) are in the RPMs of the base.

## Smoke tests and scan on 2026-12-04 (`v0.3.0`)

We fetched `v0.3.0` from a local clone of the control plane with `scripts/fetch-source.sh`. The script checked that the commit is the commit of the tag. We built the image for amd64 on the local machine with the build arguments of `scripts/build-leg.sh`. This does not show that CI can fetch the source.

1. The smoke tests of the builder stage passed, with the new usage text of `acpctl`.
2. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe http://127.0.0.1:1/` exited 1.
3. `acp-deploy images` with the test inventory `inventory.compose-test.json` listed `echo` as an image. With `inventory.example.json`, it did not list `echo`.
4. `go version -m` on the four binaries shows go1.27.4 and the module version `v0.3.0`. On `acpctl`, it shows `vcs.revision=beee7507…` and `vcs.modified=false`.
5. `grype --fail-on critical` and `grype --only-fixed --fail-on high` both passed (grype 0.115.0, database built 2026-12-04). The image has no Critical, no High and no Go module finding. The 46 Low and Medium findings (16 Low, 30 Medium) are in the RPMs of the base.

## Smoke tests and scan on 2026-12-02 (`v0.2.0`, a candidate that was never merged)

We fetched `v0.2.0` from a local clone of the control plane with `scripts/fetch-source.sh`. The script checked that the commit is the commit of the tag. We built the image for amd64 on the local machine with the build arguments of `scripts/build-leg.sh`. This does not show that CI can fetch the source.

1. The smoke tests of the builder stage passed, with the new usage text of `acpctl`.
2. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe http://127.0.0.1:1/` exited 1.
3. `acp-deploy images` with the test inventory `inventory.compose-test.json` listed `echo` as an image. With `inventory.example.json`, it did not list `echo`.
4. `go version -m` on `control-plane`, `acp-deploy` and `acpctl` shows go1.27.4, the module version `v0.2.0`, `vcs.revision=163a4d3d…` and `vcs.modified=false`.
5. `grype --fail-on critical` and `grype --only-fixed --fail-on high` both passed (grype 0.115.0, database built 2026-12-02). The image has no Critical, no High and no Go module finding. The 43 Low and Medium findings (16 Low, 27 Medium) are in the RPMs of the base.

## Smoke tests and scan on 2026-11-29 (`v0.1.1`)

We fetched `v0.1.1` from a local clone of the control plane with `scripts/fetch-source.sh`. The script checked that the commit is the commit of the tag. We built the image for amd64 on the local machine. This does not show that CI can fetch the source.

1. The smoke tests of the builder stage passed.
2. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe http://127.0.0.1:1/` exited 1.
3. `acp-deploy images` with the test inventory `inventory.compose-test.json` listed `echo` as an image. With `inventory.example.json`, it did not list `echo`.
4. `go version -m` on `control-plane` and `acp-deploy` shows go1.27.4, the module version `v0.1.1`, `vcs.revision=076796bc…` and `vcs.modified=false`.
5. `grype --fail-on critical` and `grype --only-fixed --fail-on high` both passed (grype 0.115.0, database built 2026-11-28). The image has no Critical, no High and no Go module finding. The 43 Low and Medium findings are in the RPMs of the base.

## Smoke tests and scan on 2026-11-28 (`v0.1.0`)

We fetched `v0.1.0` with `scripts/fetch-private.sh` and the git credential of the operator, and built it for amd64 on the local machine. This does not show that CI can fetch the source: CI needs the secret.

1. In the builder stage, `control-plane` without its settings stopped with "ACP_API_ADDR is required".
2. `acp-deploy images` listed the images of a render, `postgres` included.
3. `ssh-bastion` without its settings stopped with "bad configuration".
4. `acpctl` without a command printed its usage.
5. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe http://127.0.0.1:1/` exited 1.
6. `go version -m` on `control-plane` shows go1.27.4, the module version `v0.1.0`, `vcs.revision=4bc09dbf…` and `vcs.modified=false`.
7. `grype --fail-on critical` and `grype --only-fixed --fail-on high` both passed (grype 0.115.0, database built 2026-11-28). The image has no Critical, no High and no Go module finding. The 43 Low and Medium findings are in the RPMs of the base.

## Smoke tests and scan on 2026-11-20 (first candidate)

We built the candidate pin `717a78a1` for amd64 on the local machine:

1. In the builder stage, `control-plane` without its settings stopped with "ACP_API_ADDR is required".
2. `acp-deploy images` listed the 7 images of a render.
3. `ssh-bastion` without its host key stopped with "bad configuration".
4. `acpctl` without a command printed its usage.
5. In the image, the user is `uid=1001(acp) gid=0(root)`. `acp-deploy probe` against a closed port exited 1.
6. `go version -m` on `control-plane` shows the module version `v0.0.0-20261120141448-717a78a18c60`, `vcs.revision=717a78a1…` and `vcs.modified=false`.
7. `grype --fail-on critical` and `grype --only-fixed --fail-on high` both passed. The grype database was built on 2026-11-18. The image has no Critical, no High and no Go module finding. The 26 Low and Medium findings are in the RPMs of the base.

## Issues

* [The agentic-iam-controlplane source repository is private](/issues/the-agentic-iam-controlplane-source-repository-is-private--01a1f9e94eac.md)

## Related

* [keto-cue](/images/keto-cue--01a1dbce4e47.md): the relation store of the control plane.
* [Build track](/architecture/build-track--01a18382f2d2.md)
* [Required labels on built images](/architecture/required-labels-on-built-images--01a18382f2eb.md)
* [Images overview](/images/images-overview--01a1837da526.md)
