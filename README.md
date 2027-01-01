# Trusted Service Containers

Service containers for the Infrashift platform, published to GHCR with a
verifiable chain of custody: pinned upstream → scanned → policy-gated →
signed by three separate actors → promoted.

Sibling to [`infrashift/trusted-base-images`](https://github.com/infrashift/trusted-base-images),
which builds the UBI base images this repo builds on.

---

## Two tracks, one pipeline

The images divide into two kinds, and that split drives the whole design.

### Mirror track — we do not rebuild

`traefik`, `postgres`, `nexus3`, `mssql`, `whoami`, `ollama` arrive as the vendor built
them, and for Docker Hardened Images already attested; `mssql` arrives with a
Notary Project signature we verify. Rebuilding them would destroy the
vendor's signature and, for DHI, their zero-known-CVE claim. So we copy them **content-addressed**,
preserving OCI referrers, and layer our own scan, signing and policy gate on top.

The load-bearing property:

```console
$ regctl manifest head ghcr.io/infrashift/trusted-service-containers/trusted/traefik:3-debian13
sha256:…
$ regctl manifest head dhi.io/traefik:3-debian13
sha256:…   # identical
```

**The digest is the claim.** The reference repo stamps an
`io.infrashift.image.upstream.digest` label because it builds its images; we
cannot add a label without changing the digest, and the replacement is stronger
— a label is something we assert, a digest is a fact anyone can re-derive with
no trust in us at all. It is checked five times, by three different actors, at
three stages.

### Build track — no official UBI variant exists

The Ory services, NATS and Dapr publish only distroless, Alpine and Windows
variants. All are static `CGO_ENABLED=0` Go binaries, so we build them from a
pinned source **commit** onto our own `ubi9-micro`.

| Image | Upstream | Track |
|---|---|---|
| `kratos` `hydra` `keto` `oathkeeper` | `github.com/ory/*` | `v26.x.y`, lockstep |
| `nats` | `github.com/nats-io/nats-server` | `v2.14.z` |
| `daprd` `dapr-placement` `dapr-scheduler` | `github.com/dapr/dapr` | `v1.18.z`, lockstep |
| `keto-cue` (first-party) | `github.com/infrashift/keto-cue` | pinned commit; no release tags yet |
| `chit` (first-party: `chitd` + `chit-reconcile`) | `github.com/infrashift/chit` | pinned commit; no release tags yet |
| `agentic-iam-controlplane` (first-party: `control-plane` + `acp-deploy`, `ssh-bastion`, `acpctl`; go1.27) | `github.com/infrashift/agentic-iam-controlplane` (private source, ADR-013; public images) | `v0.6.1` |
| `sshadowforge` (first-party: `sfd-gateway` + projector, migrate, streams, init, probe, keytool, hooks; go1.27) | `github.com/infrashift/sshadowforge` (private source, ADR-013; public images) | pinned commit; no release tags yet |
| `sshadowforge-git` (first-party: `sfd-gitd` + dispatcher, hooks, probe; `git-core`, `openssh-clients` on ubi9-minimal) | `github.com/infrashift/sshadowforge` (private) | same pin as `sshadowforge` |
| `sshadowforge-runner` (first-party: `sfd-runner`, probe, `cuix`, `cuix-repo`; `git-core`, `openssh-clients` on ubi9-minimal) | `github.com/infrashift/sshadowforge` (private) | same pin as `sshadowforge` |
| `sshadowforge-build-agent` (first-party: `sfd-build-agent`, probe, `cuix`) | `github.com/infrashift/sshadowforge` (private) | same pin as `sshadowforge` |
| `omni-tuf-registry` (first-party: ingestor, worker, symbol indexer, read proxy, bootstrap; go1.27) | `github.com/infrashift/omni-tuf-registry` (private source, ADR-013; public images) | pinned commit; no release tags yet |
| `omni-tuf-signer` (first-party: the signer alone) | `github.com/infrashift/omni-tuf-registry` (private) | same pin as `omni-tuf-registry` |
| `cuix-signer` (first-party; go1.27) | `github.com/infrashift/cuix` (private source, ADR-013; public images) | pinned commit; no release tags yet |
| `omni-tuf-edge` (first-party: `caddy` with no routes, from the module pin in `tools/caddy`) | `github.com/infrashift/omni-tuf-registry` (private) | same pin as `omni-tuf-registry` |

Our own `github.com/infrashift/*` services build on the same track, but no
vendor binary exists to cross-check them against. Their entries declare
`firstParty` with a reason instead
([ADR-008](./.okfw/decisions/adr-008-a-first-party-build-declares-that-no-vendor-binary-exists--01a1dbc581d4.md)).

#### Package kind — signed RPMs, no compiler

Software that is not Go, and that its vendor ships as signed RPMs, is a build
entry of kind `package` ([ADR-009](./.okfw/decisions/adr-009-a-package-build-installs-signed-rpms-at-pinned-nevras--01a1dd2247a6.md)).
It installs exact NEVRAs from one pinned repository and key onto our
`ubi9-minimal`, with `gpgcheck=1` and `repo_gpgcheck=1`, and the review actor
re-derives the installed set, the repository file and the key live from GHCR.

| Image | Repository | Track |
|---|---|---|
| `postgresql17` | PGDG EL9 (UBI9 AppStream has no PostgreSQL 17) | `17.x`, per-arch NEVRAs |

#### Native kind — compiled on UBI from a pinned commit

C software that no free signed repository ships is a built entry of kind
`native` ([ADR-010](./.okfw/decisions/adr-010-valkey-and-litellm-build-on-ubi-as-the-kind-native--01a1dee688b9.md)).
It compiles the pinned commit on a pinned UBI builder, with the compiler from
the signed UBI repositories, onto `ubi9-minimal`. The source also pins the
vendor's release archive by sha256, and `scripts/fetch-archive.sh` fails the
build unless the archive's file tree equals the commit's. There is no vendor
binary comparison; the binary hash is recorded as a change detector.

| Image | Source | Track |
|---|---|---|
| `valkey` | `valkey-io/valkey`, archive sha256 from `valkey-io/valkey-hashes` | `9.1.x`, built with TLS |

Python software is kind `native` with language `python`: a committed hash lock
(`locks/<image>/requirements.txt`, sha256-pinned in `versions.json`) installed
with `pip --require-hashes --no-deps --only-binary=:all:` into a venv on the
Python 3.12 of UBI. The review requires the venv in the image to hold exactly
the lock.

| Image | Pinned input | Notes |
|---|---|---|
| `litellm` | `locks/litellm/requirements.txt` (`litellm[proxy]==1.109.1` + `redis`, 117 wheels) | No Node.js, no Prisma: the proxy without a database |

---

## Consuming the images

```
ghcr.io/infrashift/trusted-service-containers/trusted/<service>:<tag>
```

Mirror-track tags **are** the upstream tags, so migration is a one-line change:

```diff
- dhi.io/traefik:3-debian13
+ ghcr.io/infrashift/trusted-service-containers/trusted/traefik:3-debian13
```

Alongside the rolling tag, each release also publishes immutable
`<tag>-<shortsha>` and `<tag>-<YYYYMMDD>` variants.

**There is no `:latest`.** Across twelve services with runtime and dev
variants it has no defensible meaning, and it invites pulling a `-dev` image —
root, with a shell and a package manager — into production.

### Verify what you pulled

```bash
# Our review verdict, signed by the Review actor
cosign verify-attestation \
  --key .github/pdp/public-keys/review.pub \
  --type https://infrashift.io/attestation/review/v1 \
  --insecure-ignore-tlog \
  ghcr.io/infrashift/trusted-service-containers/trusted/traefik:3-debian13

# For mirrored DHI images, the vendor's own attestations rode along
regctl artifact list ghcr.io/infrashift/trusted-service-containers/trusted/traefik:3-debian13
```

### Images built from a private source

A few first-party sources live in private repositories
(`sources.<name>.private` in `versions.json`, ADR-013). CI fetches them with a
read-only credential in one step of its own; nothing else changes. Their images
are published to the same public namespaces, pulled anonymously, and verified
exactly as above, with the same keyed and keyless (Rekor) attestations and the
same public evidence. The binaries and the SBOM are public; the source is not.

### `quarantine/` is a documented state, not a bin

An image that fails policy is still mirrored, scanned, signed, and carries a
signed verdict recording exactly why it failed. What is withheld is the clean
upstream-shaped tag under `trusted/`. Quarantined images get **only** an
immutable `-<shortsha>` tag, so a registry-mirror typo cannot silently resolve
to one — using it requires naming the exact commit.

---

## How a change flows

```
PR ──► pr-gate.yml      repo gate: secrets, schema, policy tests, lints
       build.yml        mirror legs + build legs → signed evidence
       review.yml       re-verify independently, evaluate policy, sign a verdict
merge► release.yml      promote to trusted/ or quarantine/, dual-sign
       cleanup-dev.yml  remove this PR's development images
```

Three GitHub Environments hold three different cosign keys under the **same**
secret name. Isolation comes entirely from the `environment:` binding, and
`Review-Actor` has Required Reviewers — so a Review signature *is* proof a human
approved.

Two scheduled workflows watch for drift: `drift-base.yml` (our UBI base) and
`drift-upstream.yml` (every pinned upstream). Both propose changes **inside**
each entry's declared track and never widen one.

---

## Policy

One file, one package: `.github/pdp/policies.rego` (`tsc.pdp`), with 85 tests
and a fail-closed contract documented at the top.

**One CVE gate for every image**, regardless of trust class or track: Criticals
block unconditionally; Highs block when upstream has published a fix (a re-pin
clears them); unfixable Highs are recorded but never block, because no action we
control clears them and blocking would gate every image on a vendor's backport
schedule.

The only per-image escape is a dated, justified entry in
`.github/pdp/exceptions.yaml` — capped at 90 days, evaluated against a caller-
supplied `evaluated_at` so a decision replays identically a year later. Waived
findings are reported in a distinct `waived` state, never silently dropped.

`upstream_trust` drives **signature verification only**, never CVE thresholds:

| class | meaning |
|---|---|
| `dhi` | Docker Hardened Images; verified against a TOFU-pinned copy of Docker's keyring |
| `internal` | our own base images, verified against the sibling repo's release key |
| `notation` | Notary Project signatures (`mssql`); verified with `notation` against a TOFU-pinned vendor root CA under `.github/pdp/keyring/`, with the signing identity pinned to the vendor's leaf subject |
| `none` | unverifiable *by us*, which is not the same as unsigned. `cosign download signature oryd/kratos:v26.2.0` returns `Cert: false, Chain: false` — a keyed signature whose public key the vendor does not publish |

---

## Local development

```bash
make -f Ops.mk help
make -f Ops.mk validate      # schema, gitleaks config, policy tests, all lints
make -f Ops.mk verify-pins   # re-resolve every pin against the live registries
```

`versions.json` is the sovereign source of truth; no digest is hardcoded
anywhere else. It sits behind `@infrashift/security-admins` because a `track`
widening is a one-character-class edit, indistinguishable at a glance from a
routine digest bump, that converts every future release from a reviewed decision
into an automated one.

## Project knowledge

The architecture, the decisions, the runbooks, the open issues and the plans
are in an [OKF wiki](https://github.com/infrashift/okf-wiki) in `.okfw/`,
written in Simplified Technical English. Humans and AI agents read and write
the same wiki.

1. Start at the [wiki map](./.okfw/wiki-map--01a1837da4d8.md).
2. Open the overview of one bundle, then only the concepts you need.
3. List the open issues with `okfw search --kind issue --tag open`.

The wiki is the tracker of record: issues are recorded there, not in GitHub
Issues ([ADR-007](./.okfw/decisions/adr-007-the-wiki-is-the-tracker-of-record--01a18382f505.md)).
Run `make -f Ops.mk check-wiki` after you change a concept.

## Further reading

- [`SETUP-ENVIRONMENTS.md`](SETUP-ENVIRONMENTS.md) — one-time setup runbook
- [Architecture overview](./.okfw/architecture/architecture-overview--01a1837da50c.md) —
  the system and the reasoning behind it
- [ADR-004: Dual provenance](./.okfw/decisions/adr-004-dual-provenance-is-an-observation-not-a-gate--01a18382f4a6.md) —
  what the binary cross-check does and does not prove, with measurements
