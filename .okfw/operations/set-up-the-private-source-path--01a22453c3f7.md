---
id: "01a22453-c3f7-75a9-a1ed-d761eb797a9c"
title: "Set up the private source path"
type: "runbook"
tags:
  - "runbook"
  - "private-source"
  - "onboarding"
  - "registry"
created: "2026-11-28T16:45:00-06:00"
timestamp: "2026-11-28T16:45:00-06:00"
description: "The one-time owner steps before the first image from a private source builds: the read-only token on Build-Actor, three private GHCR packages per image, and the checks."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T16:45:00-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/SETUP-ENVIRONMENTS.md"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/private-source.sh"
    title: "scripts/private-source.sh"
---

# Set up the private source path

Do these steps once, before the first pull request that builds an image from a private source. The pipeline cannot do them, and it fails closed until they are done. [ADR-013](/decisions/adr-013-a-private-source-builds-with-a-read-only-credential-into-private-packages--01a22453c3f6.md) gives the reasons. Section 12 of `SETUP-ENVIRONMENTS.md` has the same steps with the commands.

## 1. Declare the source

In `versions.json`, set `private: true` on the source. If `go.mod` requires a private module, add it to `privateGoModules`. The image must be kind `build` and must declare `firstParty`. Run `make -f Ops.mk validate`.

## 2. Make the read-only token

1. Make a fine-grained personal access token. Resource owner: `infrashift`. Repository access: only the private sources and the repositories of the `privateGoModules`. Permission: Contents read-only. Expiry: 90 days or less.
2. If the organization requires approval for fine-grained tokens, approve it.
3. Store it on the `Build-Actor` environment as `PRIVATE_SOURCE_READ_TOKEN`. Do not store it at the repository level.
4. When you add a private source later, add its repository to the token.

## 3. Make the private packages

Each private image needs three packages: `development-private/<service>`, `quarantine-private/<service>` and `trusted-private/<service>`. `make -f Ops.mk check-private-packages` lists them.

For each package:

1. Push a placeholder with no source label, with your own token (`write:packages`). Use the `regctl artifact put` command in `SETUP-ENVIRONMENTS.md`.
2. Set the visibility to **Private** in the package settings.
3. In "Manage Actions access", add this repository with the role **Write**. Give **Admin** on `development-private/<service>` if `cleanup-dev.yml` must delete the pull request versions.

## 4. Check

1. Run `make -f Ops.mk check-private-packages`. Each line must say `private`.
2. Open or re-run the pull request. The build log shows `private source: true`, then the fetch, then `package ...: private` before the push.
3. Read the review comment. A private leg shows counts and violation codes only. The full verdict is the review attestation on the private image.

## If a check fails

| Message | Cause | Action |
|---|---|---|
| `PRIVATE_SOURCE_READ_TOKEN is empty` | The secret is missing, or the pull request is from a fork | Do step 2, or push the branch to this repository |
| `cannot read the visibility of the package` | The package does not exist, or this repository has no access | Do step 3 |
| `has the visibility 'public'` | The package is public | Make it private. If an image was pushed while it was public, delete that version. |
| `go mod download failed` | The token cannot read a module repository | Add the repository to the token |

## Related

* [ADR-013: A private source builds with a read-only credential into private packages](/decisions/adr-013-a-private-source-builds-with-a-read-only-credential-into-private-packages--01a22453c3f6.md)
* [Add an upstream image](/operations/add-an-upstream-image--01a18383d9be.md)
* [Registry namespaces and cleanup](/architecture/registry-namespaces-and-cleanup--01a18382f3dd.md)
* [Set up a new repository from scratch](/operations/set-up-a-new-repository-from-scratch--01a18383db12.md)
