---
id: "01a22453-c3f6-7f5c-8086-84cb35cd5c52"
title: "ADR-013: A private source builds with a read-only credential into private packages"
type: "decision"
tags:
  - "decision"
  - "private-source"
  - "pipeline"
  - "registry"
  - "signing"
created: "2026-11-28T16:45:00-06:00"
timestamp: "2026-11-28T16:45:00-06:00"
description: "Accepted: a source marked private is fetched in one CI step with a read-only token, its images go only to -private GHCR packages that the pipeline checks are private, its evidence stays in those packages, and its Rekor entry is a plain signature."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T16:45:00-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/private-source.sh"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/fetch-private.sh"
    title: "scripts/fetch-private.sh"
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/private-evidence.sh"
    title: "scripts/private-evidence.sh"
---

# ADR-013: A private source builds with a read-only credential into private packages

ADR-013 adds a second path for a build entry whose source repository is private. The public path does not change.

**Status:** Accepted, 2026-11-28, by the owner (who approved the merge of #70). The separate review of `infrashift/security-admins` was not recorded.

## Context

This repository is public. Its pipeline assumes a public source:

* `scripts/fetch-source.sh` fetches the pinned commit over anonymous HTTPS. A private repository refuses that fetch.
* Each package that this repository created on GHCR is public. On 2026-11-28, `gh api orgs/infrashift/packages` listed each `trusted-service-containers/*` package as `public`. We do not know a setting that makes a new package private when a workflow of a public repository creates it.
* The workflow artifacts, the logs and the pull request comments of a public repository are public. The build uploads the evidence of each leg (SBOM, CVE scan, provenance, binary hashes) as an artifact, and the review writes the findings into a comment.
* The release signs each image a second time keyless, with the transparency log on. Rekor keeps the in-toto envelope of an attestation, so the release predicate (tags, verification result, waived CVEs) becomes public.

Two first-party sources are private: `github.com/infrashift/agentic-iam-controlplane` and `github.com/infrashift/sshadowforge`. SSHadowForge also requires the private Go module of the first one. The owner chose a private path in the pipeline over making the sources public (option 2 of the wiki issue about the private agentic-iam-controlplane repository).

## Decision

### The declaration

* `sources.<name>.private: true` marks a private source. Absent is false. Only a boolean is valid.
* A private source must have one `url` under `https://github.com/infrashift/` (no `repos`), only kind `build` may use it, and the image must declare `firstParty` ([ADR-008](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md)).
* `sources.<name>.privateGoModules` lists private Go modules that `go.mod` requires. Each is a module under `github.com/infrashift/`. It requires `private: true`, because the image contains their code.
* The JSON Schema, the repo gate (`VERSIONS_PRIVATE_*`) and `scripts/private-source.sh` hold these rules. Each script decides from the checked-out `versions.json`, never from the build matrix. The matrix guard is byte-identical in three workflows, and `review.yml` runs from the default branch, so a new matrix key would stop the review of the pull request that adds it.

### The fetch

* One secret, `PRIVATE_SOURCE_READ_TOKEN`, on the `Build-Actor` environment only. It is a fine-grained token with the permission Contents: Read-only on the private repositories only.
* One step holds it: "Fetch the private source" in `build.yml`. That step runs only `scripts/fetch-private.sh`, and only when the step before it found the source private. `scripts/lint-workflows.sh` check 13 fails on any other place.
* `scripts/fetch-private.sh` gives git the token as an HTTP header for `https://github.com/` only, through the environment. The token is not on a command line, not in `.git/config` and not in the build context; the script checks the checkout for it.
* For `privateGoModules`, the script runs `go mod download` in the pinned toolchain image, with the checkout mounted read-only and the header in a git config file mounted read-only. `go mod download` fetches and verifies modules against `go.sum`. It does not run module code. The Containerfile copies that module cache into the builder, sets `GOPROXY=off` and runs `go mod verify`. `scripts/lint-containerfiles.sh` requires these lines, and refuses a Containerfile that names the token or mounts a secret.
* The build step runs the smoke tests of the source, so it never gets the token. `scripts/build-leg.sh` stops if the token or a git config override is in its environment, and stops if the fetch step did not leave its marker at the pinned commit.
* A pull request from a fork gets no secrets. The classify step refuses a private source on a fork with a reason, and the fetch fails on an empty token. Nothing is fetched and nothing is pushed.

### The publication

* A private image goes only to `development-private/`, `quarantine-private/` and `trusted-private/`. The leg gate denies a private image in another namespace (`PRIVATE_SOURCE_PUBLIC_DESTINATION`) and a public image in these (`PUBLIC_SOURCE_PRIVATE_DESTINATION`).
* The workflow cannot set the visibility of a new package. Thus the owner creates each package once, private, and gives this repository write access. Before each push, `scripts/private-source.sh visibility` asks the GHCR API for the visibility of the package. It continues only on `private`. A missing package, an API error, `public` and `internal` stop the push. The build, the release and the manifest job check again after their push. The review checks before it reviews, and the policy denies a private leg without the visibility `private` (`PRIVATE_PACKAGE_NOT_PRIVATE`).

### The evidence and the review comment

* The evidence of a private leg does not go into the public workflow artifact. `scripts/private-evidence.sh` pushes it into the private development package as one OCI artifact, and the workflow artifact holds only a pointer.
* The review pulls the evidence by digest, only from the package that `versions.json` gives for the leg, and verifies each file against `build.pub` as for a public leg.
* The verdict on the image (the attestation) is complete. The verdict that the review uploads as a workflow artifact, and thus the pull request comment, is redacted: it keeps the leg, the verdict, the namespace, the counts and the violation codes, and removes the CVE IDs, the packages, the messages, the observations and the waivers.

### Signing and attestation

* The build, review and release attestations are keyed with the transparency log off. They are OCI artifacts in the private package, so they stay private. We keep all of them for a private image: the review and the release read them, and they leak nothing outside the package.
* The keyless pass of the release is a plain `cosign sign` for a private image, not `cosign attest`. A `hashedrekord` entry holds the Fulcio certificate, the signature and a hash of the payload. It does not hold the predicate.
* The manifest list keeps its keyless `cosign sign`. That is already a plain signature.

## What becomes public, and what does not

| Public | Not public |
|---|---|
| The source URL, the pinned commit and the ref in `versions.json` | The source code |
| The Containerfile: binary names, ports, smoke tests | The binaries and the image layers |
| The build logs: the smoke test output, the build result, counts | The SBOM, the CVE findings, the waivers, the binary hashes |
| The redacted verdict: leg, verdict, namespace, counts, violation codes | The provenance and the full verdict |
| The Rekor entry: the certificate of the release workflow of this repository, and a hash | The image digest in clear text, the tags and the release predicate |

We accept the left column. This repository already names the source, the commit and the build recipe in public files. The workflow identity in the certificate is this public repository.

## Threats that stay

* Any person who can push a branch to this repository can change `scripts/fetch-private.sh` in a pull request and read the token in CI. The cosign build key has the same exposure today. The token can only read the named private repositories. The repository writers are the trust boundary.
* A person with admin rights on a package can make it public after a push. The pipeline sees it at the next check and stops, but it cannot undo an exposure.
* The token lives until it expires. A GitHub App installation token lives one hour; it needs an App, its private key as a secret and one more pinned action. That is the recommended next step, in its own pull request.

## Consequences

* A pull request that builds a private image fails at the fetch until the owner creates the secret. It fails at the push until the owner creates the private packages. `make -f Ops.mk check-private-packages` shows the state of the packages.
* `scripts/drift-upstream.sh` skips a private source, because it holds no credential. Each bump of a private source is a reviewed manual edit.
* A consumer needs `podman login ghcr.io` (or `docker login`) with a credential that has `read:packages` and access to the package.
* `scripts/cleanup-dev.sh` deletes the pull request versions in `development-private/` only when this repository has the role Admin on that package.

## Related

* [ADR-008: A first-party build declares that no vendor binary exists](/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md)
* [Set up the private source path](/operations/set-up-the-private-source-path--01a22453c3f7.md)
* [Registry namespaces and cleanup](/architecture/registry-namespaces-and-cleanup--01a18382f3dd.md)
* [Dual signing at release](/architecture/dual-signing-at-release--01a18382f3b7.md)
* [The review actor re-derives the facts](/architecture/the-review-actor-re-derives-the-facts--01a18382f356.md)
