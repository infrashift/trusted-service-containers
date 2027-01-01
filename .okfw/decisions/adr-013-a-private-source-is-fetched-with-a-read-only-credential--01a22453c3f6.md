---
x-okfw-id: "01a22453-c3f6-7f5c-8086-84cb35cd5c52"
title: "ADR-013: A private source is fetched with a read-only credential"
type: "decision"
tags:
  - "decision"
  - "private-source"
  - "pipeline"
  - "registry"
  - "signing"
x-okfw-created: "2026-11-28T16:45:00-06:00"
x-okfw-timestamp: "2026-11-28T18:30:00-06:00"
description: "Accepted, amended 2026-11-28: a source marked private is fetched in one CI step with a read-only token; its images are published, signed, attested and reviewed like every other image, to the public namespaces."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T18:30:00-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/fetch-private.sh"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/fetch-private.sh"
    title: "scripts/fetch-private.sh"
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/private-source.sh"
    title: "scripts/private-source.sh"
---

# ADR-013: A private source is fetched with a read-only credential

ADR-013 adds a second way to fetch the source of a build entry whose source repository is private. Everything after the fetch is the public path.

**Status:** Accepted, 2026-11-28, by the owner. The separate review of `infrashift/security-admins` was not recorded.

**Amended 2026-11-28:** "Private repos, public images." The owner chose public images. The source repositories stay private, so CI still needs the read-only token to fetch them. Their images are published to the normal public namespaces, with the normal signatures, attestations and public evidence. A private source now changes only how CI fetches it. The first design, with private GHCR packages, is under "Alternatives considered" below. Nothing of it was merged.

## Context

This repository is public. Its pipeline assumes a public source: `scripts/fetch-source.sh` fetches the pinned commit over anonymous HTTPS, and a private repository refuses that fetch.

Two first-party sources are private: `github.com/infrashift/agentic-iam-controlplane` and `github.com/infrashift/sshadowforge`. SSHadowForge also requires the private Go module of the first one. The owner wants both repositories to stay private, and accepts that the compiled binaries, the SBOMs and the scan results of their images become public.

## Decision

### The declaration

* `sources.<name>.private: true` marks a private source. It means only "the fetch needs the read-only credential". Absent is false. Only a boolean is valid.
* A private source must have one `url` under `https://github.com/infrashift/` (no `repos`), only kind `build` may use it, and the image must declare `firstParty` ([ADR-008](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md)).
* `sources.<name>.privateGoModules` lists private Go modules that `go.mod` requires. Each is a module under `github.com/infrashift/`. It requires `private: true`, because only a private source is fetched with the credential that reads the module.
* `sources.<name>.goModuleDirs` (2026-12-31) lists more directories of the source with a `go.mod` of their own, for example `tools/cuix` of sshadowforge. The fetch runs `go mod download` in each one, into the same module cache. It requires `privateGoModules`, and a path out of the source is refused.
* The JSON Schema, the repo gate (`VERSIONS_PRIVATE_*`) and `scripts/private-source.sh` hold these rules. Each script decides from the checked-out `versions.json`, never from the build matrix. The matrix guard is byte-identical in three workflows, and `review.yml` runs from the default branch, so a new matrix key would stop the review of the pull request that adds it.

### The fetch

* One secret, `PRIVATE_SOURCE_READ_TOKEN`, on the `Build-Actor` environment only. It is a fine-grained token with the permission Contents: Read-only on the private repositories only.
* One step holds it: "Fetch the private source" in `build.yml`. That step runs only `scripts/fetch-private.sh`, and only when the step before it found the source private. `scripts/lint-workflows.sh` check 13 fails on any other place.
* `scripts/fetch-private.sh` gives git the token as an HTTP header for `https://github.com/` only, through the environment. The token is not on a command line, not in `.git/config` and not in the build context; the script checks the checkout for it.
* For `privateGoModules`, the script runs `go mod download` in the pinned toolchain image, with the checkout mounted read-only and the header in a git config file mounted read-only. `go mod download` fetches and verifies modules against `go.sum`. It does not run module code. The Containerfile copies that module cache into the builder, sets `GOPROXY=off` and runs `go mod verify`. `scripts/lint-containerfiles.sh` requires these lines, and refuses a Containerfile that names the token or mounts a secret.
* The build step runs the smoke tests of the source, so it never gets the token. `scripts/build-leg.sh` stops if the token or a git config override is in its environment, and stops if the fetch step did not leave its marker at the pinned commit.
* A pull request from a fork gets no secrets. The classify step refuses a private source on a fork with a reason, and the fetch fails on an empty token. Nothing is fetched and nothing is pushed.

### The publication

After the fetch, an image from a private source takes the same path as every other first-party image, for example [chit](/images/chit--01a1dbd53dc3.md):

* It goes to `development/`, and the release promotes it to `trusted/` or `quarantine/`. See [Registry namespaces and cleanup](/architecture/registry-namespaces-and-cleanup--01a18382f3dd.md).
* The build, review and release attestations are keyed with the transparency log off. The release adds the keyless attestation with the transparency log on (Rekor), as for every image. See [Dual signing at release](/architecture/dual-signing-at-release--01a18382f3b7.md).
* The evidence (SBOM, CVE scan, provenance, binary hashes) is the public workflow artifact, and the pull request comment has the full review verdict.
* The leg gate does not know whether a source is private. It allows only the three public namespaces.

## What becomes public, and what does not

| Public | Not public |
|---|---|
| The source URL, the pinned commit and the ref in `versions.json` | The source code |
| The Containerfile: binary names, ports, smoke tests | The `.git` history of the source |
| The images: the compiled binaries and the image layers | The read-only token |
| The SBOM, the CVE findings, the waivers, the binary hashes, the provenance | |
| The full review verdict, the Rekor entries and the release predicate | |

The owner accepts the left column. A Go binary carries its module list and its build information (`go version -m`), so the SBOM and the binaries name the modules and the commit of the private source.

## Threats that stay

* Any person who can push a branch to this repository can change `scripts/fetch-private.sh` in a pull request and read the token in CI. The cosign build key has the same exposure today. The token can only read the named private repositories. The repository writers are the trust boundary.
* The token lives until it expires. A GitHub App installation token lives one hour; it needs an App, its private key as a secret and one more pinned action. That is the recommended next step, in its own pull request.

## Consequences

* A pull request that builds an image from a private source fails at the fetch until the owner creates the secret. The secret was set on `Build-Actor` on 2026-11-29T00:00:14Z.
* `scripts/drift-upstream.sh` skips a private source, because it holds no credential. Each bump of a private source is a reviewed manual edit.
* A consumer pulls the image anonymously and verifies it as any other image. No `podman login` is needed.
* `scripts/cleanup-dev.sh` cleans the pull request versions in `development/` as for every image.

## Alternatives considered

### Private packages for the images (rejected 2026-11-28)

The first design of this ADR, accepted in the morning of 2026-11-28 and amended the same day before it merged, kept the images private as well:

* An image from a private source went only to `development-private/`, `quarantine-private/` and `trusted-private/`. The leg gate denied a private image in a public namespace and a public image in a private one.
* The workflow cannot set the visibility of a new package, so the owner had to create each package once, private, with a placeholder, and give this repository write access in the GitHub UI. Each push, the review, the release and the manifest job asked the GHCR API for the visibility and stopped on anything but `private`.
* The evidence went into the private package as an OCI artifact, and the public workflow artifact held only a pointer. The review comment showed a redacted verdict: counts and violation codes only.
* The keyless release pass was a plain `cosign sign` for a private image, so that Rekor did not keep the release predicate.

The owner rejected it:

* The owner accepts that the binaries and the SBOMs of the two private repositories become public. Only the source has to stay private.
* Private packages need owner steps in the UI for each package (three per image, nine for the three images), and a consumer needs a credential to pull. The visibility checks, the private evidence store and the redacted verdict were a second publication path that only these images used.

The nine `*-private/` placeholder packages were deleted through the API on 2026-11-28.

### Make the sources public

Rejected by the owner: the source repositories stay private.

## Related

* [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
* [Registry namespaces and cleanup](/architecture/registry-namespaces-and-cleanup--01a18382f3dd.md)
* [Dual signing at release](/architecture/dual-signing-at-release--01a18382f3b7.md)
* [The review actor re-derives the facts](/architecture/the-review-actor-re-derives-the-facts--01a18382f356.md)
