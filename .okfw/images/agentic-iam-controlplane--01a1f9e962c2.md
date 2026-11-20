---
id: "01a1f9e9-62c2-7c18-9081-ed66b8412ffa"
title: "agentic-iam-controlplane"
type: "image"
tags:
  - "image"
  - "agentic-iam-controlplane"
  - "build"
  - "first-party"
created: "2026-11-20T11:03:04-06:00"
timestamp: "2026-11-20T11:03:04-06:00"
description: "The infrashift control plane for agent identity and access: control-plane, acp-deploy, ssh-bastion and acpctl, built first-party from a pinned infrashift commit onto ubi9-micro with the go1.27 toolchain."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-20T11:03:04-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/versions.json"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/Containerfiles/agentic-iam-controlplane.Containerfile"
    title: "agentic-iam-controlplane.Containerfile"
  - resource: "https://github.com/infrashift/agentic-iam-controlplane/blob/717a78a18c6054146f138a98b8831b71511c9a6c/deploy/Containerfile"
    title: "agentic-iam-controlplane deploy/Containerfile"
---

# agentic-iam-controlplane

agentic-iam-controlplane is the infrashift control plane for agent identity and access. The image holds the server `control-plane`, the deploy tool `acp-deploy`, the reference bastion `ssh-bastion` and the operator CLI `acpctl`. We build it from our own pinned commit, and no vendor image of it exists.

## Track

Build track. We compile the four binaries from the pinned `sources.agentic-iam-controlplane` commit onto our `ubi9-micro` base, with `Containerfiles/agentic-iam-controlplane.Containerfile`. See [Build track](/architecture/build-track--01a18382f2d2.md).

The control plane publishes no release tags. Thus `sources.agentic-iam-controlplane.ref` is the Go pseudo-version of the pinned commit, and the track admits only that shape. A person bumps `commit` and `ref` together, in a reviewed pull request.

The first pin is `717a78a1`, the merge of pull request 6 of the control plane. That pull request added its Podman Quadlet deployment (its ISSUE-021 and ADR-0022).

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

The binaries embed the database migrations, the catalog and the Quadlet templates. Thus the image needs no runtime file. We do not build `mcp-echo`, which is a test upstream. We do not build `egress-ep` and `ssh-ep` either. These Enforcement points run beside the agents, not in the control plane deployment.

## Runtime

* Ports: 5680, 5681, 5682. The render of the control plane sets the addresses; these are its defaults.
* Command: `control-plane`. The server needs its settings, for example `ACP_API_ADDR`.
* User: 1001 (`acp`), group 0, home `/home/acp`, with tzdata. The Quadlet units run the image read-only with `User=1001`.
* Build: `CGO_ENABLED=0`, `GOWORK=off`, `-trimpath`, `-s -w`, `GOTOOLCHAIN=local`.
* The control plane has no version variable. The entry sets `noVersionSymbol` and an empty `ldflagsVars`, and the build passes no `-X`. The server reads the module version from the Go build info.

## Smoke tests and scan on 2026-11-20

We built the pin `717a78a1` for amd64 on the local machine:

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
