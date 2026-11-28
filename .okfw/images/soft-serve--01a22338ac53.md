---
id: "01a22338-ac53-74d7-bdde-7ceea664b543"
title: "soft-serve"
type: "image"
tags:
  - "image"
  - "soft-serve"
  - "build"
created: "2026-11-28T11:34:06-06:00"
timestamp: "2026-11-28T11:34:06-06:00"
description: "The Soft Serve Git server, built from source onto ubi9-minimal with git-core from the signed UBI repositories; the repository server of SSHadowForge."
status: "draft"
generated:
  by: "claude-code/opus-5-5"
  at: "2026-11-28T11:34:06-06:00"
resource: "https://github.com/infrashift/trusted-service-containers/blob/main/versions.json"
sources:
  - resource: "https://github.com/infrashift/trusted-service-containers/blob/main/Containerfiles/soft-serve.Containerfile"
    title: "soft-serve.Containerfile"
  - resource: "https://github.com/charmbracelet/soft-serve/tree/52ba4c852667ff464675b0876fcb1ca2da257dce"
    title: "soft-serve v0.12.4"
---

# soft-serve

Soft Serve is a self-hosted Git server for SSH, HTTP and the git protocol. We build `soft` from source onto `ubi9-minimal`, and the runtime stage installs `git-core` from the signed UBI repositories.

## Track

Build track. We compile `soft` from the pinned `sources.soft-serve` commit with `Containerfiles/soft-serve.Containerfile`. The source track is the 0.12 minor line. The vendor image is Alpine, and no UBI-based Soft Serve exists. See [Build track](/architecture/build-track--01a18382f2d2.md).

Soft Serve runs `git` for each clone and each push. Its repository hooks are `bash` scripts. `ubi9-micro` has no package manager, so this entry declares `build.runtimePackages` (`git-core`) and runs on `ubi9-minimal`. See [ADR-013: A build entry can install runtime packages from UBI](/decisions/adr-013-a-build-entry-can-install-runtime-packages-from-ubi--01a22338ac40.md).

The first pin is v0.12.4, commit `52ba4c85`. It is the last release: Charm archived the repository on 2026-10-26. See [Soft Serve is archived upstream and v0.12.4 has a fixable High in golang.org/x/net](/issues/soft-serve-is-archived-upstream-and-v0-12-4-has-a-fixable-high-in-golang-org-x-net--01a223409e23.md).

## Trust class

`internal`. We verify our `ubi9-minimal` base against the release key of `infrashift/trusted-base-images`. See [Upstream trust classes](/architecture/upstream-trust-classes--01a18382f3fb.md).

The binary cross-check compares our binary with `/usr/local/bin/soft` in `docker.io/charmcli/soft-serve`, tier `best-effort`. The vendor signs the image keylessly. On 2026-11-28, `cosign verify` verified the signature on the v0.12.4 index. The certificate identity was the `goreleaser.yml` workflow of `charmbracelet/meta`, for the ref `refs/tags/v0.12.4`. The cross-check class is `none`, because the cross-check enum has no class for a keyless signature. The vendor built with go1.27.3 and without `-trimpath`, so a byte mismatch proves nothing. See [ADR-004: Dual provenance is an observation, not a gate](/decisions/adr-004-dual-provenance-is-an-observation-not-a-gate--01a18382f4a6.md).

## Enforcement

`observe`, from 2026-11-28. The local scan found one High with a fix, so each leg goes to `quarantine/` until the issue above closes.

## Variants and platforms

One variant, `runtime`. Architectures: `amd64`, `arm64`. The upstream index also has arm/v7. We do not build it.

## Runtime

* Ports: 23231 (SSH), 23232 (HTTP), 23233 (stats, on `localhost` by default) and 9418 (git daemon). All are above 1024.
* Data path: `/soft-serve` (`SOFT_SERVE_DATA_PATH`), a volume. On the first start, `soft serve` writes `config.yaml`, the SSH host keys, the SQLite database, `hooks/` and the repositories there. The volume must be writable by UID 1001 or by group 0.
* Entry point: `soft serve`, as in the vendor image. `/usr/local/bin/soft` is a symlink to `/usr/bin/soft`.
* User: 1001, group 0.
* `CI=1` is set, as in the vendor image.
* A deployment sets `SOFT_SERVE_INITIAL_ADMIN_KEYS`.

## Verification on 2026-11-28 (amd64)

* The builder smoke test printed `soft version v0.12.4 (52ba4c8)`.
* The runtime smoke test, as UID 1001, found `git version 2.52.0` and started `soft serve` on an empty data path.
* A container from the image ran as `uid=1001(soft) gid=0(root)`. A repository was created over SSH. A push over SSH, a clone over SSH and a clone over HTTP succeeded.
* An executable `pre-receive` and `post-receive` in `/soft-serve/hooks/` ran as UID 1001 on a push. A `pre-receive` that exits 1 refused the push.
* The image started with `--read-only` and a writable `/soft-serve` volume.

## Notes

* The flags come from `goreleaser-soft-serve.yaml` of `charmbracelet/meta`: `CGO_ENABLED=0`, `-s -w`, and `-X` for `main.Version` (with the `v`), `main.CommitSHA` (full) and `main.CommitDate` (UTC). We add `-trimpath`.
* `modernc.org/sqlite` is pure Go, so `CGO_ENABLED=0` is correct.
* Licence: MIT.
* Consumer: `infrashift/sshadowforge`. Its ADR-0011 requires each service image from this repository, pinned by digest (its ISSUE-002). It used `docker.io/charmcli/soft-serve:v0.12.1` before. SSHadowForge puts two static Go hook binaries into the `hooks/` directory of the data path at run time.

## Issues and waivers

Open issues:

* [Soft Serve is archived upstream and v0.12.4 has a fixable High in golang.org/x/net](/issues/soft-serve-is-archived-upstream-and-v0-12-4-has-a-fixable-high-in-golang-org-x-net--01a223409e23.md)

## Related

* [ADR-013: A build entry can install runtime packages from UBI](/decisions/adr-013-a-build-entry-can-install-runtime-packages-from-ubi--01a22338ac40.md)
* [Images overview](/images/images-overview--01a1837da526.md)
* [Add an upstream image](/operations/add-an-upstream-image--01a18383d9be.md)
