---
x-okfw-id: "01a22453-c3f7-75a9-a1ed-d761eb797a9c"
title: "Set up the private source path"
type: "runbook"
tags:
  - "runbook"
  - "private-source"
  - "onboarding"
x-okfw-created: "2026-11-28T16:45:00-06:00"
x-okfw-timestamp: "2026-11-28T18:30:00-06:00"
description: "The one-time owner step before the first image from a private source builds: the read-only token on Build-Actor; the image then publishes like every other image."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T18:30:00-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/SETUP-ENVIRONMENTS.md"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/scripts/fetch-private.sh"
    title: "scripts/fetch-private.sh"
---

# Set up the private source path

Do these steps before the first pull request that builds an image from a private source. The pipeline cannot create the token, and the fetch fails closed until it exists. [ADR-013](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md) gives the reasons. Section 12 of `SETUP-ENVIRONMENTS.md` has the same steps with the commands.

A private source changes only the fetch. The image goes to the public namespaces `development/`, `quarantine/` and `trusted/`, with the normal signatures and the public evidence, as every other image. There are no packages to create.

## 1. Declare the source

In `versions.json`, set `private: true` on the source. If `go.mod` requires a private module, add it to `privateGoModules`. If the private module is in a `go.mod` of a different directory, add that directory to `goModuleDirs`. The image must be kind `build` and must declare `firstParty`. Run `make -f Ops.mk validate`.

## 2. Make the read-only token

Done for `agentic-iam-controlplane` and `sshadowforge`: the secret was set on `Build-Actor` on 2026-11-29T00:00:14Z. On 2026-12-31 two private sources came: `cuix` and `omni-tuf-registry`. Add the two repositories to the token before the first build of their images.

1. Make a fine-grained personal access token. Resource owner: `infrashift`. Repository access: only the private sources and the repositories of the `privateGoModules`. Permission: Contents read-only. Expiry: 90 days or less.
2. If the organization requires approval for fine-grained tokens, approve it.
3. Store it on the `Build-Actor` environment as `PRIVATE_SOURCE_READ_TOKEN`. Do not store it at the repository level.
4. When you add a private source later, add its repository to the token.

## 3. Check

1. Open or re-run the pull request. The build log shows `private source: true`, then the fetch, then the build into `development/<service>`.
2. Read the review comment as for every image. See [Read the review comment before you merge an image PR](/operations/read-the-review-comment-before-you-merge-an-image-pr--01a18383daeb.md).

## If a check fails

| Message | Cause | Action |
|---|---|---|
| `PRIVATE_SOURCE_READ_TOKEN is empty` | The secret is missing, or the pull request is from a fork | Do step 2, or push the branch to this repository |
| `go mod download failed` | The token cannot read a module repository | Add the repository to the token |
| `holds a git credential` | The token reached the build step | Fix the workflow; `scripts/lint-workflows.sh` check 13 shows where |

## Related

* [ADR-013: A private source is fetched with a read-only credential](/decisions/adr-013-a-private-source-is-fetched-with-a-read-only-credential--01a22453c3f6.md)
* [Add an upstream image](/operations/add-an-upstream-image--01a18383d9be.md)
* [Registry namespaces and cleanup](/architecture/registry-namespaces-and-cleanup--01a18382f3dd.md)
* [Set up a new repository from scratch](/operations/set-up-a-new-repository-from-scratch--01a18383db12.md)
