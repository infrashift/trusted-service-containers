---
x-okfw-id: "01a18382-f2d2-779c-b8ab-e40475dcd46d"
title: "Build track"
type: "component"
tags:
  - "architecture"
  - "build"
x-okfw-created: "2026-10-28T12:15:59-05:00"
x-okfw-timestamp: "2026-10-28T12:23:40-05:00"
description: "How the build track compiles a pinned source commit onto our ubi9-micro base, and what each of the three Containerfile stages does."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-10-28T12:23:40-05:00"
resource: "https://github.com/infrashift/trusted-service-containers/tree/main/Containerfiles"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/fetch-source.sh"
    title: "fetch-source.sh"
---

# Build track

The build track compiles each image from a pinned source commit onto our own `ubi9-micro` base. We use it when no official UBI variant of the image exists.

## Why we build

The Ory services, NATS and Dapr publish only distroless, Alpine and Windows variants. We verified that no official UBI variant exists. We did not assume it. The later images (Prometheus, Loki, SeaweedFS and the NATS exporter) have the same problem. Their vendor image is Alpine, Debian or distroless, or their UBI image needs an entitled pull. All these services are static Go binaries with `CGO_ENABLED=0`. Thus we build them from a pinned source commit, not from a tag.

## Images on the build track

| Group | Images | Source |
|---|---|---|
| Ory, lockstep | [kratos](/images/kratos--01a183832d7f.md), [hydra](/images/hydra--01a183832d9f.md), [keto](/images/keto--01a183832dc0.md), [oathkeeper](/images/oathkeeper--01a183832de0.md) | `sources.ory` |
| NATS | [nats](/images/nats--01a183832e00.md), [prometheus-nats-exporter](/images/prometheus-nats-exporter--01a183832f0f.md) | `sources.nats`, `sources.prometheus-nats-exporter` |
| Dapr, lockstep | [daprd](/images/daprd--01a183832e23.md), [dapr-placement](/images/dapr-placement--01a183832e48.md), [dapr-scheduler](/images/dapr-scheduler--01a183832e6e.md) | `sources.dapr` |
| Observability | [prometheus](/images/prometheus--01a183832e94.md), [loki](/images/loki--01a183832eba.md) | `sources.prometheus`, `sources.loki` |
| Storage | [seaweedfs](/images/seaweedfs--01a183832ee2.md) | `sources.seaweedfs` |
| infrashift, first-party | [keto-cue](/images/keto-cue--01a1dbce4e47.md), [chit](/images/chit--01a1dbd53dc3.md) | `sources.keto-cue`, `sources.chit` |
| infrashift, first-party, private source (ADR-013) | [agentic-iam-controlplane](/images/agentic-iam-controlplane--01a1f9e962c2.md), [sshadowforge](/images/sshadowforge--01a2246860da.md), [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md), [omni-tuf-signer](/images/omni-tuf-signer--01a2cd13a8c3.md), [omni-tuf-registry](/images/omni-tuf-registry--01a2cd13a8db.md), [sshadowforge-runner](/images/sshadowforge-runner--01a2cd13a8ed.md), [sshadowforge-build-agent](/images/sshadowforge-build-agent--01a2cd13a902.md), [cuix-signer](/images/cuix-signer--01a2cd13a919.md), [omni-tuf-edge](/images/omni-tuf-edge--01a2cd13a931.md) | `sources.agentic-iam-controlplane`, `sources.sshadowforge`, `sources.omni-tuf-registry`, `sources.cuix` |

"Lockstep" means that one source tag produces all the images of the group. A partial bump is a defect. The drift workflow must propose all images of the group together.

## The three stages of a Containerfile

Each file in `Containerfiles/` has three stages. Each stage exists for a verified reason.

| Stage | From | What it does |
|---|---|---|
| `builder` | the pinned toolchain image | Compiles the pinned source commit with the flags of the vendor release pipeline, not the flags of the upstream development Dockerfile. |
| `certs` | the pinned `ubi9-minimal` | Gives the CA trust bundle. `ubi9-micro` has no CA trust paths, so each outbound TLS call fails without it. |
| runtime | the pinned `ubi9-micro` | Holds the binary. It has `bash` and coreutils but no package manager. |

The runtime stage does these steps:

1. Copy the CA bundle from `certs`.
2. Assert that the CA bundle is larger than 100000 bytes. Then a truncated bundle fails the build.
3. Copy the zoneinfo files from the toolchain image, because `ubi9-micro` has none. Without them, `time.LoadLocation()` fails for all zones except UTC.
4. Append a passwd entry for UID 1001 in group 0. `ubi9-micro` has no `useradd`.
5. Set group 0 on the writable paths.
6. Run `chmod g=u` on the writable paths. Then the image runs under the OpenShift arbitrary-UID SCC.
7. Run as `USER 1001`. Each port is above 1024, so the user needs no capability to bind it.

An image that needs RPMs at run time, for example git and ssh for [sshadowforge-git](/images/sshadowforge-git--01a2246860db.md), uses the pinned `ubi9-minimal` as its runtime base and lists the RPM names in `build.runtimePackages`. `scripts/build-leg.sh` passes them as `RUNTIME_PACKAGES`. `scripts/lint-containerfiles.sh` requires that the runtime stage installs exactly `${RUNTIME_PACKAGES}` with `microdnf`, on a `ubi9-minimal` base, and it refuses each signature bypass. It also refuses an RPM install in a runtime stage without `build.runtimePackages`.

## First-party images

Some images are our own infrashift services. No vendor publishes them, so no vendor binary exists for the cross-check. Their entries declare `firstParty` with a reason in place of `crosscheck`:

```json
"firstParty": { "noVendorBinary": true, "reason": "<why no vendor binary exists>" }
```

1. Declare `firstParty` only for a source under `https://github.com/infrashift/`. The repo gate and the PDP deny it for any other source.
2. Do not delete `crosscheck` to get this mode. An entry without both blocks fails the schema and the repo gate.
3. Do not put crosscheck ARGs or the `io.infrashift.build.crosscheck.image` label in the Containerfile. `scripts/lint-containerfiles.sh` rejects them.

The pipeline records the hash of our binary as the observation `FIRST_PARTY_BUILD`.

A program without a version variable cannot get an `-X` stamp. The Go linker ignores `-X` for a symbol that does not exist. For such a program, set `build.noVersionSymbol` to the reason and set `ldflagsVars` to `{}`. The schema accepts an empty `ldflagsVars` only with that reason, and `scripts/lint-containerfiles.sh` then rejects any `-X`. Chit uses this. See [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md).

## Smoke tests

Each builder stage runs the new binary once, for example with `--version` or `--help`. This test finds a binary that links but does not run. For example, `daprd` without its component tag compiles, but it panics at its first start. Some smoke tests also compare the version output with the expected value. They capture the output and do not pipe it into `grep -q`, because SIGPIPE under `pipefail` fails the build.

## The package kind

Some software is not Go, and its vendor ships signed RPMs for RHEL. PostgreSQL is an example. For this software, a build entry has the kind `package`. It installs exact NEVRAs from one pinned repository onto our base, and runs no compiler. It has no toolchain, no source commit and no binary cross-check. Its provenance is the package set: the base, the repository, the key and the NEVRAs. The review actor re-derives each one from `versions.json` and from the image on GHCR. See [ADR-009: A package build installs signed RPMs at pinned NEVRAs](/decisions/adr-009-a-package-build-installs-signed-rpms-at-pinned-nevras--01a1dd2247a6.md).

| Image | Repository | Base |
|---|---|---|
| [postgresql17](/images/postgresql17--01a1dd2247ba.md) | `packageRepos.pgdg17-el9` | `ubi9-minimal` |

## The native kind

Some software is C, and no free signed repository ships it. Valkey is an example. For this software, a built entry has the kind `native`. It compiles the pinned source commit on a pinned UBI builder (`builder`, a key of `bases`), with the compiler from the Red Hat signed UBI repositories, onto our `ubi9-minimal`. See [ADR-010: Valkey and LiteLLM build on UBI as the kind native](/decisions/adr-010-valkey-and-litellm-build-on-ubi-as-the-kind-native--01a1dee688b9.md).

* The source pins a release archive by the sha256 that the vendor publishes in a second place (`sources.<s>.archive`). `scripts/fetch-archive.sh` fails the build unless the archive has that sha256 and its file tree equals the tree of the commit.
* The Containerfile has two stages: the builder and the runtime. The lint rejects a signature bypass, an extra repository, and a compiler in the runtime stage.
* There is no vendor binary comparison. The build records the sha256 of our binary as a change detector, and the review holds the builder, the base, the commit and the archive against `versions.json`.
* The matrix emits a native image as a `build` leg. A native leg rebuilds when its source, its builder or its base changes.

Language `python` has no git source. Its pinned input is a hash lock in `locks/<image>/requirements.txt`, pinned by sha256 in `native.lock`. The builder installs it with `pip --require-hashes --no-deps --only-binary=:all:` into a venv that has no pip. The review requires that the lock in the checkout, the copy of the lock in the image and the Python distributions in the venv agree. `scripts/check-locks.sh` holds each lock to its pin.

| Image | Language | Pinned input | Builder and base |
|---|---|---|---|
| [valkey](/images/valkey--01a1df5f8878.md) | `c` | `sources.valkey` (commit and release archive) | `ubi9-minimal` |
| [litellm](/images/litellm--01a1df710394.md) | `python` | `locks/litellm/requirements.txt` | `ubi9-minimal` |

## Source fetch

`scripts/fetch-source.sh` fetches the pinned commit, not the tag, and asserts that the tag resolves to that commit. Some upstreams stamp a short commit whose length git chooses dynamically. A shallow clone gives a shorter value, so `versions.json` pins `shortCommit` as data.

A private source does not use the anonymous fetch. `scripts/fetch-private.sh` fetches it, and its private Go modules, with a read-only token in a step of its own. After the fetch, the image builds, publishes and is signed like every other image. See [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md).

## Related

* [Required labels on built images](/architecture/required-labels-on-built-images--01a18382f2eb.md)
* [Toolchain pins](/architecture/toolchain-pins--01a18382f31f.md)
* [Pins and tracks in versions.json](/architecture/pins-and-tracks-in-versions-json--01a18382f304.md)
* [ADR-004: Dual provenance is an observation, not a gate](/decisions/adr-004-dual-provenance-is-an-observation-not-a-gate--01a18382f4a6.md): the binary cross-check against the vendor image.
* [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md): the mode for our own services.
* [Mirror track](/architecture/mirror-track--01a18382f29c.md)
* [Architecture overview](/architecture/architecture-overview--01a1837da50c.md)
* [Eight build Containerfiles say that fetch-source.sh removes .git](/issues/eight-build-containerfiles-say-that-fetch-source-sh-removes-git--01a18395b4ba.md)
* [ADR-009: A package build installs signed RPMs at pinned NEVRAs](/decisions/adr-009-a-package-build-installs-signed-rpms-at-pinned-nevras--01a1dd2247a6.md)
* [ADR-010: Valkey and LiteLLM build on UBI as the kind native](/decisions/adr-010-valkey-and-litellm-build-on-ubi-as-the-kind-native--01a1dee688b9.md)
